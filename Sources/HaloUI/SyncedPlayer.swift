import AVFoundation
import Foundation
import HaloCore

/// Set HALO_DEBUG=1 to print playback diagnostics to stderr.
func debugLog(_ message: @autoclosure () -> String) {
    if ProcessInfo.processInfo.environment["HALO_DEBUG"] != nil {
        FileHandle.standardError.write(Data("[gg] \(message())\n".utf8))
    }
}

/// Plays every camera of a recording in lockstep.
///
/// Each camera gets its own AVPlayer whose item is a composition of that camera's segment files
/// laid end to end, so a multi-file drive plays as one continuous timeline. All players are started
/// against the same host-clock instant with `setRate(_:time:atHostTime:)`, and any drift is corrected.
@MainActor
final class SyncedPlayer: ObservableObject {
    @Published private(set) var players: [CameraPosition: AVPlayer] = [:]
    @Published private(set) var cameras: [CameraPosition] = []
    @Published private(set) var recordingID: Recording.ID?
    @Published private(set) var duration: Double = 0
    @Published var currentTime: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    /// Bumped each time a recording plays to its end (for "play next").
    @Published private(set) var finishedCount = 0
    /// Play once loaded: Settings > "Play clips when selected" (off by default), or "play next".
    private var playWhenLoaded = false
    @Published var rate: Float = 1 {
        didSet { if isPlaying { startAll(at: currentTime) } }
    }

    static let frameDuration = 1.0 / 30.0
    static let rates: [Float] = [0.25, 0.5, 1, 2, 4, 8]

    private var master: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var loadToken = UUID()
    private var isScrubbing = false
    private var ticks = 0

    // MARK: Loading

    /// `autoplay`: start playing once loaded; nil uses the "Play clips when selected" setting.
    func load(_ recording: Recording, metadata: RecordingMetadata?, autoplay: Bool? = nil) {
        playWhenLoaded = autoplay ?? UserDefaults.standard.bool(forKey: "player.autoplay")
        let token = UUID()
        loadToken = token
        teardown()
        recordingID = recording.id
        isLoading = true
        currentTime = 0

        Task {
            let built = await Self.buildItems(for: recording)
            guard self.loadToken == token else { return }

            var players: [CameraPosition: AVPlayer] = [:]
            for (camera, item) in built.items {
                let p = AVPlayer(playerItem: item)
                p.automaticallyWaitsToMinimizeStalling = false  // required for setRate(_:time:atHostTime:)
                p.isMuted = true
                p.actionAtItemEnd = .pause
                players[camera] = p
            }
            self.sourceAssets = built.sourceAssets
            self.players = players
            self.cameras = players.keys.sorted()
            self.duration = built.duration
            self.master = players[.frontCenter] ?? self.cameras.first.flatMap { players[$0] }

            // Wait until every item can play (local files: usually well under a second).
            for _ in 0..<100 {
                if players.values.allSatisfy({ $0.currentItem?.status == .readyToPlay }) { break }
                if players.values.contains(where: { $0.currentItem?.status == .failed }) { break }
                try? await Task.sleep(for: .milliseconds(30))
            }
            guard self.loadToken == token else { return }
            self.installObservers()
            self.isLoading = false
            if self.playWhenLoaded { self.play() } else { self.seekAll(to: 0, exact: true) }
            debugLog("loaded \(recording.id): duration \(built.duration)s, cameras \(self.cameras.map(\.rawValue))")
            for (cam, p) in players {
                let item = p.currentItem
                debugLog("  \(cam.rawValue): status \(item?.status.rawValue ?? -1) error \(String(describing: item?.error)) size \(item?.presentationSize ?? .zero)")
            }
            try? await Task.sleep(for: .seconds(2))
            for (cam, p) in players {
                debugLog("  after 2s \(cam.rawValue): time \(p.currentTime().seconds) rate \(p.rate) status \(p.currentItem?.status.rawValue ?? -1) size \(p.currentItem?.presentationSize ?? .zero) tcs \(p.timeControlStatus.rawValue) reason \(p.reasonForWaitingToPlay?.rawValue ?? "-")")
            }
        }
    }

    private struct BuiltItems {
        var items: [CameraPosition: AVPlayerItem]
        var duration: Double
        /// The source files. Compositions only point at these, so they must stay alive while playing.
        var sourceAssets: [AVURLAsset]
    }

    private var sourceAssets: [AVURLAsset] = []

    /// One composition per camera. Segments are laid end to end; if a camera is missing from a
    /// segment (or its file is shorter) the gap is left empty so all cameras stay aligned.
    private static func buildItems(for recording: Recording) async -> BuiltItems {
        let cameras = recording.cameras
        var compositions: [CameraPosition: (AVMutableComposition, AVMutableCompositionTrack)] = [:]
        for cam in cameras {
            let comp = AVMutableComposition()
            if let track = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                compositions[cam] = (comp, track)
            }
        }

        var cursor = CMTime.zero
        var sourceAssets: [AVURLAsset] = []
        for segment in recording.segments {
            // Load every camera's track for this segment first, so we know the segment's length.
            var tracks: [CameraPosition: (AVAssetTrack, CMTimeRange)] = [:]
            for (cam, url) in segment.files {
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                sourceAssets.append(asset)
                if let track = try? await asset.loadTracks(withMediaType: .video).first,
                   let range = try? await track.load(.timeRange) {
                    tracks[cam] = (track, range)
                }
            }
            let segDuration = tracks.values.map(\.1.duration).max() ?? .zero
            guard segDuration > .zero else { continue }

            for cam in cameras {
                guard let (_, compTrack) = compositions[cam] else { continue }
                var inserted = CMTime.zero
                if let (track, range) = tracks[cam] {
                    do {
                        try compTrack.insertTimeRange(range, of: track, at: cursor)
                        inserted = range.duration
                        if let t = try? await track.load(.preferredTransform) { compTrack.preferredTransform = t }
                    } catch {
                        inserted = .zero
                    }
                }
                if inserted < segDuration {
                    compTrack.insertEmptyTimeRange(CMTimeRange(start: cursor + inserted, duration: segDuration - inserted))
                }
            }
            cursor = cursor + segDuration
        }

        var items: [CameraPosition: AVPlayerItem] = [:]
        for (cam, (comp, _)) in compositions {
            let item = AVPlayerItem(asset: comp)
            item.preferredForwardBufferDuration = 2
            items[cam] = item
        }
        return BuiltItems(items: items, duration: cursor.seconds, sourceAssets: sourceAssets)
    }

    private func installObservers() {
        guard let master else { return }
        timeObserver = master.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: master.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Only treat this as the end if we really are at the end.
                let t = self.master?.currentTime().seconds ?? 0
                debugLog("didPlayToEnd at \(t) of \(self.duration)")
                guard t >= self.duration - 0.5 else { return }
                self.pauseAll()
                self.currentTime = self.duration
                self.finishedCount += 1
            }
        }
    }

    private func tick(_ time: CMTime) {
        guard !isScrubbing else { return }
        currentTime = time.seconds
        guard isPlaying else { return }
        ticks += 1
        // About once a second, check the other cameras haven't drifted from the master.
        if ticks % 15 == 0, let master {
            let m = master.currentTime().seconds
            let drift = players.values.map { abs($0.currentTime().seconds - m) }.max() ?? 0
            if drift > 0.08 { startAll(at: m) }
        }
    }

    private func teardown() {
        if let timeObserver, let master { master.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        players.values.forEach { $0.pause() }
        players = [:]
        cameras = []
        master = nil
        sourceAssets = []
        isPlaying = false
        duration = 0
    }

    /// Stop and let go of every video file (before a drive is ejected or a recording deleted).
    func unload() {
        teardown()
        recordingID = nil
        currentTime = 0
    }

    // MARK: Transport

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard !players.isEmpty else { return }
        if currentTime >= duration - 0.05 { currentTime = 0 }
        startAll(at: currentTime)
    }

    func pause() {
        pauseAll()
        if let master { currentTime = master.currentTime().seconds }
        // Line every camera up on the exact frame we stopped on.
        seekAll(to: currentTime, exact: true)
    }

    private func pauseAll() {
        players.values.forEach { $0.pause() }
        isPlaying = false
    }

    /// Starts every player from `seconds` at the same host-clock instant.
    private func startAll(at seconds: Double) {
        let t = CMTime(seconds: seconds, preferredTimescale: 600)
        let start = CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(seconds: 0.12, preferredTimescale: 1_000_000_000)
        for p in players.values where p.currentItem?.status == .readyToPlay {
            p.setRate(rate, time: t, atHostTime: start)
        }
        isPlaying = true
    }

    /// Moves every camera to `seconds`. Resumes playback afterwards if it was playing.
    func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, duration))
        currentTime = clamped
        if isPlaying {
            startAll(at: clamped)
        } else {
            seekAll(to: clamped, exact: true)
        }
    }

    private func seekAll(to seconds: Double, exact: Bool) {
        let t = CMTime(seconds: seconds, preferredTimescale: 600)
        let tol = exact ? CMTime.zero : CMTime(seconds: 0.25, preferredTimescale: 600)
        for p in players.values {
            p.seek(to: t, toleranceBefore: tol, toleranceAfter: tol)
        }
    }

    // Scrubbing: fast, approximate seeks while dragging; one exact seek on release.
    func beginScrub() {
        isScrubbing = true
        if isPlaying { pauseAll(); wasPlayingBeforeScrub = true }
    }

    func scrub(to seconds: Double) {
        currentTime = seconds
        seekAll(to: seconds, exact: false)
    }

    func endScrub() {
        isScrubbing = false
        if wasPlayingBeforeScrub {
            wasPlayingBeforeScrub = false
            startAll(at: currentTime)
        } else {
            seekAll(to: currentTime, exact: true)
        }
    }

    private var wasPlayingBeforeScrub = false

    func step(frames: Int) {
        if isPlaying { pause() }
        seek(to: currentTime + Double(frames) * Self.frameDuration)
    }

    func skip(seconds: Double) { seek(to: currentTime + seconds) }
}
