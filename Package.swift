// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Halo",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "HaloCore", targets: ["HaloCore"]),
        .library(name: "HaloRender", targets: ["HaloRender"]),
        .library(name: "HaloUI", targets: ["HaloUI"]),
        .executable(name: "HaloMac", targets: ["HaloMac"]),
        .executable(name: "ggscan", targets: ["ggscan"]),
        .executable(name: "ggrender", targets: ["ggrender"]),
    ],
    targets: [
        // Drive scanning and MP4 metadata parsing. Foundation only.
        .target(name: "HaloCore"),
        // Metal renderer for the 360° surround view, plus vehicle camera profiles.
        .target(name: "HaloRender", dependencies: ["HaloCore"],
                // Built-in vehicle profiles as .halocal (JSON) files.
                resources: [.copy("Profiles")]),
        // Screens, synced playback and the library, shared by the Mac and iOS apps.
        .target(name: "HaloUI", dependencies: ["HaloCore", "HaloRender"],
                // Short sample clip shown with "Try Sample Videos" (made by Scripts/make_sample.py).
                resources: [.copy("Resources/SampleDrive")]),
        // The macOS app (packaged by Scripts/package-app.sh). The iOS app lives in Apps/iOS.
        .executableTarget(name: "HaloMac", dependencies: ["HaloUI"]),
        // Command-line scanner, handy for checking a drive without the UI.
        .executableTarget(name: "ggscan", dependencies: ["HaloCore"]),
        // Renders the 360° view from still frames, for checking calibration.
        .executableTarget(name: "ggrender", dependencies: ["HaloCore", "HaloRender"]),
        // Exports a recording like the app's Export button, for testing.
        .executableTarget(name: "ggexport", dependencies: ["HaloCore", "HaloRender", "HaloUI"]),
        // Finds people and animals in recordings like the app's smart review, for testing.
        .executableTarget(name: "ggdetect", dependencies: ["HaloCore", "HaloUI"]),
        // Blurs people, faces and readable text in a video, for the shipped sample clips.
        .executableTarget(name: "ggprivacy"),
        // Marker calibration from the command line: print the kit, test on synthetic frames, solve a clip.
        .executableTarget(name: "ggmarker", dependencies: ["HaloCore", "HaloRender", "HaloUI"]),
        .testTarget(name: "HaloCoreTests", dependencies: ["HaloCore", "HaloRender"]),
    ],
    swiftLanguageModes: [.v5]
)
