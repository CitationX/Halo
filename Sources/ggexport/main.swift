import Foundation
import HaloCore
import HaloRender
@testable import HaloUI

// Exports a recording the same way the app does, for testing.
// Usage: ggexport <drive folder> [all|front|rear|left|right|360|view|top|orbit|toporbit] [whole|trigger]

let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: ggexport <drive folder> [all|front|rear|left|right|360|view|top|orbit|toporbit] [whole|trigger]")
    exit(1)
}
let recordings = DriveScanner.scan(root: URL(fileURLWithPath: args[1]))
guard let rec = recordings.first else { print("no recordings"); exit(1) }
let meta = DriveScanner.loadMetadata(for: rec)

let choice = args.count > 2 ? args[2] : "all"
var options = ExportOptions()
switch choice {
case "front": options.layout = .single(.frontCenter)
case "rear": options.layout = .single(.rearCenter)
case "left": options.layout = .single(.sideLeft)
case "right": options.layout = .single(.sideRight)
default: options.layout = .allCameras
}
if args.count > 3, args[3] == "trigger" { options.range = .aroundTrigger(before: 10, after: 10) }

Task { @MainActor in
    do {
        let start = Date()
        let exporter: any RecordingExporter
        switch choice {
        case "360":
            exporter = SurroundExporter(recording: rec, metadata: meta, kind: .sphere360, range: options.range, showOverlay: false)
        case "view", "orbit":
            exporter = SurroundExporter(recording: rec, metadata: meta,
                                        kind: .view(SphereViewState(yaw: -30, pitch: -12, fov: 95), birdsEye: false, orbit: choice == "orbit"),
                                        range: options.range, showOverlay: true)
        case "top", "toporbit":
            exporter = SurroundExporter(recording: rec, metadata: meta,
                                        kind: .view(SphereViewState(yaw: 0, pitch: 0, fov: 95), birdsEye: true, orbit: choice == "toporbit"),
                                        range: options.range, showOverlay: true)
        default:
            exporter = ClipExporter(recording: rec, metadata: meta, options: options)
        }
        let url = try await exporter.export { _ in }
        print("wrote \(url.path) in \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
        exit(0)
    } catch {
        print("export failed: \(error.localizedDescription)")
        exit(2)
    }
}
RunLoop.main.run()
