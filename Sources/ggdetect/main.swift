import Foundation
import HaloCore
@testable import HaloUI

// Finds people and animals in recordings, like the app's smart review, for testing.
// Usage: ggdetect <drive folder> [clip time prefix, e.g. 02_07_26]

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: ggdetect <drive folder> [clip time prefix]"); exit(1) }
var recordings = DriveScanner.scan(root: URL(fileURLWithPath: args[1]))
if args.count > 2 { recordings = recordings.filter { $0.segments.first?.timestampKey.hasPrefix(args[2]) == true } }

Task {
    for rec in recordings {
        let meta = DriveScanner.loadMetadata(for: rec)
        let start = Date()
        guard let result = await DetectionEngine.analyze(rec, durations: meta.segmentDurations, progress: { _ in }) else {
            print("\(rec.id): Vision couldn't analyse this clip")
            continue
        }
        let secs = Date().timeIntervalSince(start)
        let moments = result.moments.map { "\($0.kind.rawValue)@\(Int($0.time))s" }.joined(separator: " ")
        print("\(rec.segments.first?.timestampKey ?? rec.id)  \(rec.category.displayName)  \(result.detections.count) hits in \(String(format: "%.1f", secs))s  \(moments.isEmpty ? "-" : moments)")
    }
    exit(0)
}
RunLoop.main.run()
