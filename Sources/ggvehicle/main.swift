import AppKit
import SwiftUI
@testable import HaloUI

// Renders the top-down vehicle drawings to PNG on a road-coloured background, for reviewing them.
// Usage: ggvehicle <out dir>

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

@MainActor func render() {
    // Footprints (metres) from the vehicle profiles: width x length
    let models: [(String, VehicleTopView.Model, CGFloat, CGFloat)] = [
        ("R1S", .r1s, 2.04, 4.95), ("R1T", .r1t, 2.04, 5.35), ("R2", .r2, 1.88, 4.57),
    ]
    let scale: CGFloat = 90   // points per metre
    for (name, model, wm, lm) in models {
        let view = ZStack {
            Color(red: 0.36, green: 0.37, blue: 0.38)
            VehicleTopView(model: model).frame(width: wm * scale, height: lm * scale)
        }
        .frame(width: wm * scale + 160, height: lm * scale + 80)
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let cg = r.cgImage else { continue }
        let rep = NSBitmapImageRep(cgImage: cg)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(name).png"))
        print("wrote \(name).png")
    }
}

MainActor.assumeIsolated { render() }
