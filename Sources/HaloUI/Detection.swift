import AVFoundation
import CryptoKit
import Foundation
import HaloCore
import Vision

/// Which recordings people detection looks at (Settings > Smart review). Gear Guard by default: that's
/// where a person near the parked truck matters, and driving clips have pedestrians everywhere.
enum PeopleScope: String, CaseIterable, Identifiable {
    case gearGuard, gearGuardAndIncident, all
    var id: String { rawValue }
    static let key = "smartReview.scope"
    static var current: PeopleScope { PeopleScope(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .gearGuard }

    var title: String {
        switch self {
        case .gearGuard: return "Gear Guard"
        case .gearGuardAndIncident: return "Gear Guard & Incident Cam"
        case .all: return "All Recordings"
        }
    }
    /// For the Find People button: "Gear Guard Clips".
    var clipsName: String {
        switch self {
        case .gearGuard: return "Gear Guard Clips"
        case .gearGuardAndIncident: return "Gear Guard & Incident Clips"
        case .all: return "All Clips"
        }
    }

    /// In a sentence: "Gear Guard clips".
    var noun: String {
        switch self {
        case .gearGuard: return "Gear Guard clips"
        case .gearGuardAndIncident: return "Gear Guard & Incident clips"
        case .all: return "clips"
        }
    }

    func includes(_ c: ClipCategory) -> Bool {
        let gg: [ClipCategory] = [.gearGuardEvent, .gearGuardIncident, .gearGuardStarred, .gearGuardOther]
        switch self {
        case .gearGuard: return gg.contains(c)
        case .gearGuardAndIncident: return gg.contains(c) || c == .incident
        case .all: return true
        }
    }
}

/// Something Halo noticed in a recording.
struct Detection: Codable, Hashable {
    enum Kind: String, Codable { case person, animal }
    /// Seconds from the start of the recording.
    var time: Double
    var camera: String
    var kind: Kind
    var confidence: Float
}

struct DetectionResult: Codable, Equatable {
    static let currentVersion = 1
    var version = DetectionResult.currentVersion
    var detections: [Detection] = []

    /// Cameras that saw `kind`, counting only stretches that pass the same false-alarm rules as `moments`,
    /// in a steady order (front, rear, left, right, Gear Guard).
    func cameras(for kind: Detection.Kind) -> [CameraPosition] {
        var seen = Set<String>()
        var cluster: [Detection] = []
        func flush() {
            let strong = (cluster.map(\.confidence).max() ?? 0) >= 0.85
            if cluster.count >= 2 || strong { cluster.forEach { seen.insert($0.camera) } }
            cluster = []
        }
        for d in detections.filter({ $0.kind == kind }).sorted(by: { $0.time < $1.time }) {
            if let last = cluster.last, d.time - last.time > 3 { flush() }
            cluster.append(d)
        }
        flush()
        return CameraPosition.allCases.filter { seen.contains($0.rawValue) }
    }

    var hasPeople: Bool { moments.contains { $0.kind == .person } }
    var hasAnimals: Bool { moments.contains { $0.kind == .animal } }

    /// One marker per stretch of activity: detections of the same kind less than 3 s apart are merged.
    /// A stretch counts only if it was seen in at least two frames, or once with high confidence:
    /// on real footage a lone low-confidence hit is almost always a false alarm.
    /// `camera`: the camera that saw it most (ties: the more confident one).
    var moments: [(time: Double, kind: Detection.Kind, camera: CameraPosition?)] {
        var out: [(time: Double, kind: Detection.Kind, camera: CameraPosition?)] = []
        for kind in [Detection.Kind.person, .animal] {
            var cluster: [Detection] = []
            func flush() {
                guard let first = cluster.first else { return }
                let strong = (cluster.map(\.confidence).max() ?? 0) >= 0.85
                if cluster.count >= 2 || strong {
                    let byCamera = Dictionary(grouping: cluster, by: \.camera)
                    let main = byCamera.max { a, b in
                        a.value.count != b.value.count ? a.value.count < b.value.count
                            : (a.value.map(\.confidence).max() ?? 0) < (b.value.map(\.confidence).max() ?? 0)
                    }?.key
                    out.append((first.time, kind, main.flatMap(CameraPosition.init(rawValue:))))
                }
                cluster = []
            }
            for d in detections.filter({ $0.kind == kind }).sorted(by: { $0.time < $1.time }) {
                if let last = cluster.last, d.time - last.time > 3 { flush() }
                cluster.append(d)
            }
            flush()
        }
        return out.sorted { $0.time < $1.time }
    }
}

/// "Show this camera": sent when a people marker is tapped. The Cameras view enlarges that camera;
/// the 360° view turns to face it.
@MainActor
final class CameraFocusRequest: ObservableObject {
    static let shared = CameraFocusRequest()
    private(set) var camera: CameraPosition?
    @Published private(set) var serial = 0

    func show(_ camera: CameraPosition) {
        self.camera = camera
        serial += 1
    }
}

/// Finds people and animals in recordings with Apple's on-device Vision framework.
/// Looks at one frame per second from every camera; results are cached on disk.
enum DetectionEngine {
    static let framesPerSecond = 1.0
    static let minimumConfidence: Float = 0.5

    /// Same key every time the drive is plugged in: file names and sizes, not full paths (an iPhone or
    /// iPad can mount the same drive at a different path each time).
    static func cacheKey(for rec: Recording) -> String {
        let files = rec.segments.flatMap { $0.files.values }.map { url -> String in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return "\(url.lastPathComponent):\(size)"
        }
        let text = "v\(DetectionResult.currentVersion)|" + files.sorted().joined(separator: "|")
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// In Application Support, which the system doesn't clear to free space (unlike Caches).
    static let cacheFolder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("HaloDetections", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func cached(_ rec: Recording) -> DetectionResult? {
        let url = cacheFolder.appendingPathComponent(cacheKey(for: rec) + ".json")
        guard let data = try? Data(contentsOf: url),
              let r = try? JSONDecoder().decode(DetectionResult.self, from: data),
              r.version == DetectionResult.currentVersion else { return nil }
        return r
    }

    static func save(_ result: DetectionResult, for rec: Recording) {
        let url = cacheFolder.appendingPathComponent(cacheKey(for: rec) + ".json")
        if let data = try? JSONEncoder().encode(result) { try? data.write(to: url) }
    }

    /// Analyses every camera of every segment. `progress` gets 0...1.
    /// Returns nil if Vision couldn't analyse most frames (nothing should be cached then).
    static func analyze(_ rec: Recording, durations: [Double], progress: @escaping @Sendable (Double) -> Void) async -> DetectionResult? {
        var jobs: [(URL, String, Double, Double)] = []   // file, camera, segment start, segment length
        var start = 0.0
        for (i, seg) in rec.segments.enumerated() {
            let length = i < durations.count && durations[i] > 0 ? durations[i] : 120
            for cam in seg.cameras where cam != .gearGuard || seg.files.count == 1 {
                if let url = seg.files[cam] { jobs.append((url, cam.rawValue, start, length)) }
            }
            start += length
        }
        let total = jobs.reduce(0) { $0 + max(1, Int($1.3 * framesPerSecond)) }
        var done = 0
        var analysed = 0
        var failed = 0
        var detections: [Detection] = []
        for (url, camera, segStart, length) in jobs {
            if Task.isCancelled { break }
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.maximumSize = CGSize(width: 640, height: 512)
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.4, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.4, preferredTimescale: 600)
            let times = stride(from: 0.5, to: length, by: 1 / framesPerSecond).map { CMTime(seconds: $0, preferredTimescale: 600) }
            for await item in gen.images(for: times) {
                if Task.isCancelled { break }
                done += 1
                if done % 8 == 0 { progress(Double(done) / Double(max(total, 1))) }
                guard let image = try? item.image else { continue }
                let t = segStart + item.requestedTime.seconds
                do {
                    detections += try detect(in: image).map { Detection(time: t, camera: camera, kind: $0.0, confidence: $0.1) }
                    analysed += 1
                } catch {
                    failed += 1
                }
            }
        }
        progress(1)
        if Task.isCancelled || analysed == 0 || failed > analysed { return nil }
        return DetectionResult(detections: detections.sorted { $0.time < $1.time })
    }

    /// People and animals in one frame. Throws if Vision couldn't run (so a failure isn't saved as "nobody").
    static func detect(in image: CGImage) throws -> [(Detection.Kind, Float)] {
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = false
        let animals = VNRecognizeAnimalsRequest()
        #if targetEnvironment(simulator)
        // The simulator has no Neural Engine; Vision only works there on the CPU.
        people.usesCPUOnly = true
        animals.usesCPUOnly = true
        #endif
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([people, animals])
        var out: [(Detection.Kind, Float)] = []
        if let best = people.results?.map(\.confidence).max(), best >= minimumConfidence { out.append((.person, best)) }
        if let best = animals.results?.map(\.confidence).max(), best >= minimumConfidence { out.append((.animal, best)) }
        return out
    }
}

/// Detection results for the open drive, and the background scans that fill them in.
@MainActor
final class DetectionStore: ObservableObject {
    static let shared = DetectionStore()

    @Published private(set) var results: [Recording.ID: DetectionResult] = [:]
    /// Recording being analysed and how far along (0...1).
    @Published private(set) var analyzing: (id: Recording.ID, progress: Double)?
    /// "Find people" over the whole drive: clips done / total.
    @Published private(set) var batch: (done: Int, total: Int)?

    private var queue: [(Recording, [Double])] = []
    private var worker: Task<Void, Never>?

    /// Picks up results already saved for these recordings (cheap; no analysis).
    func loadCached(_ recordings: [Recording]) {
        Task.detached(priority: .utility) {
            let found = Dictionary(uniqueKeysWithValues: recordings.compactMap { rec in
                DetectionEngine.cached(rec).map { (rec.id, $0) }
            })
            await MainActor.run { self.results.merge(found) { _, new in new } }
        }
    }

    /// Analyse one recording now (e.g. it was just opened), ahead of anything queued.
    func analyzeSoon(_ rec: Recording, durations: [Double]) {
        guard results[rec.id] == nil, analyzing?.id != rec.id else { return }
        queue.removeAll { $0.0.id == rec.id }
        queue.insert((rec, durations), at: 0)
        startWorker()
    }

    /// Analyse every recording that hasn't been analysed yet.
    func analyzeAll(_ recordings: [Recording], metadata: [Recording.ID: RecordingMetadata]) {
        let todo = recordings.filter { results[$0.id] == nil }
        guard !todo.isEmpty else { return }
        queue += todo.map { ($0, metadata[$0.id]?.segmentDurations ?? []) }
        batch = (0, todo.count)
        startWorker()
    }

    func cancelAll() {
        queue.removeAll()
        worker?.cancel()
        worker = nil
        analyzing = nil
        batch = nil
    }

    /// Forget results (new drive).
    func reset() {
        cancelAll()
        results = [:]
    }

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, !Task.isCancelled, !self.queue.isEmpty {
                let (rec, durations) = self.queue.removeFirst()
                if self.results[rec.id] != nil { self.bump(); continue }
                if let cached = DetectionEngine.cached(rec) {
                    self.results[rec.id] = cached
                    self.bump()
                    continue
                }
                self.analyzing = (rec.id, 0)
                let id = rec.id
                let result = await Task.detached(priority: .utility) {
                    await DetectionEngine.analyze(rec, durations: durations) { p in
                        Task { @MainActor in
                            if self.analyzing?.id == id { self.analyzing = (id, p) }
                        }
                    }
                }.value
                if Task.isCancelled { break }
                if let result {
                    DetectionEngine.save(result, for: rec)
                    self.results[rec.id] = result
                }   // else: Vision couldn't run; leave it unreviewed so it can be tried again
                self.analyzing = nil
                self.bump()
            }
            self?.analyzing = nil
            self?.worker = nil
            if self?.queue.isEmpty == true { self?.batch = nil }
        }
    }

    private func bump() {
        if let b = batch { batch = (min(b.done + 1, b.total), b.total) }
    }
}
