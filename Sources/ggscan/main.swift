import Foundation
import HaloCore

// Usage: ggscan <drive folder>
// Prints every recording found, with its length, cameras and GPS point.

let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: ggscan <path to Rivian drive or a copy of it>")
    exit(1)
}
let root = URL(fileURLWithPath: args[1])
let info = DriveScanner.driveInfo(at: root)
let fmt = FloatingTime.formatter("yyyy-MM-dd HH:mm:ss")

print("Drive: \(root.path)")
print("Rivian drive: \(info.looksLikeRivianDrive ? "yes" : "no")")
if let sig = info.signatureText { print("Signature: \(sig)") }
if let d = info.setupDate { print("Set up: \(fmt.string(from: d))") }

let start = Date()
let recordings = DriveScanner.scan(root: root)
print("Found \(recordings.count) recordings (\(recordings.reduce(0) { $0 + $1.fileCount }) files) in \(String(format: "%.2f", Date().timeIntervalSince(start)))s\n")

for rec in recordings {
    let meta = DriveScanner.loadMetadata(for: rec)
    let loc = meta.location.map { String(format: "%.4f, %.4f", $0.latitude, $0.longitude) } ?? "no GPS"
    let tz = meta.utcOffsetSeconds.map { String(format: "UTC%+.1f", Double($0) / 3600) } ?? "UTC?"
    let cams = rec.cameras.map(\.displayName).joined(separator: ",")
    print("\(fmt.string(from: rec.floatingStart))  \(rec.category.displayName.padding(toLength: 20, withPad: " ", startingAt: 0))  \(rec.segments.count) seg  \(String(format: "%6.1f", meta.totalDuration))s  \(tz)  [\(cams)]  \(loc)")
}
