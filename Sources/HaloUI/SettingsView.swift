import Foundation
import SwiftUI

/// The app's caches (thumbnails, map snippets, smart-review results): size, clearing, and an automatic trim.
enum CacheManager {
    static var folders: [URL] {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        // Thumbnails can be rebuilt; people-detection results live in Application Support so they're kept.
        return [base.appendingPathComponent("HaloThumbnails", isDirectory: true), DetectionEngine.cacheFolder]
    }

    /// Bytes used by Halo's caches.
    static func size() -> Int64 {
        var total: Int64 = 0
        for folder in folders {
            for file in files(in: folder) {
                total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }

    static func clear(onlyDetections: Bool = false) {
        for folder in folders where !onlyDetections || folder.lastPathComponent == "HaloDetections" {
            for file in files(in: folder) { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Keeps thumbnails under `limit` bytes by removing the least recently used ones. Cheap; run at launch.
    static func trim(limit: Int64 = 500 * 1024 * 1024) {
        guard let thumbs = folders.first else { return }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentAccessDateKey]
        var entries = files(in: thumbs).compactMap { url -> (URL, Int64, Date)? in
            guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, Int64(v.fileSize ?? 0), v.contentAccessDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        entries.sort { $0.2 < $1.2 }   // oldest first
        for (url, bytes, _) in entries where total > limit * 8 / 10 {
            try? FileManager.default.removeItem(at: url)
            total -= bytes
        }
    }

    private static func files(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    }
}

/// Settings and About, shared by the Mac Settings window and the iOS settings sheet.
public struct SettingsView: View {
    @AppStorage("cameraDisplayMode") private var displayMode: CameraDisplayMode = .layout
    @AppStorage("player.maximized") private var maximized = false
    @AppStorage("smartReview.auto") private var autoReview = true
    @AppStorage("player.autoplay") private var autoplay = false
    @AppStorage("player.autoplayNext") private var autoplayNext = false
    @AppStorage(PeopleScope.key) private var peopleScope: PeopleScope = .gearGuard
    @State private var cacheBytes: Int64?
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        Form {
            Section("Viewing") {
                Picker("Start with", selection: $displayMode) {
                    ForEach(CameraDisplayMode.allCases) { Text($0.label).tag($0) }
                }
                .tint(Color.haloValue)
                Toggle("Bigger video (hide the map)", isOn: $maximized).tint(.haloAmber)
                Toggle("Play clips when selected", isOn: $autoplay).tint(.haloAmber)
                Toggle("Play next clip automatically", isOn: $autoplayNext).tint(.haloAmber)
            }

            Section {
                Picker("Find people in", selection: $peopleScope) {
                    ForEach(PeopleScope.allCases) { Text($0.title).tag($0) }
                }
                .tint(Color.haloValue)
                Toggle("Look for people in clips I open", isOn: $autoReview).tint(.haloAmber)
                Button("Forget Smart Review Results", role: .destructive) {
                    CacheManager.clear(onlyDetections: true)
                    Task { @MainActor in DetectionStore.shared.reset() }
                    refreshSize()
                }
            } header: {
                Text("Smart review")
            } footer: {
                Text("Halo looks for people and animals on this device with Apple's Vision framework. Nothing is uploaded. Gear Guard clips are where a person near the parked truck matters; driving clips have pedestrians everywhere and take much longer to check.")
            }

            Section {
                LabeledContent("Thumbnails and results") {
                    Text(cacheBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "…")
                        .monospacedDigit()
                }
                Button("Clear Cache", role: .destructive) {
                    CacheManager.clear()
                    Task { @MainActor in DetectionStore.shared.reset() }
                    refreshSize()
                }
            } header: {
                Text("Storage")
            } footer: {
                Text("Previews and smart-review results are kept so lists load quickly. They're rebuilt when needed, and trimmed automatically above 500 MB.")
            }

            Section("About") {
                LabeledContent("Version", value: Self.versionString)
                if let url = HaloText.privacyPolicyURL { Link("Privacy Policy", destination: url) }
                if let url = HaloText.supportURL { Link("Support", destination: url) }
                Text(HaloText.disclaimer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .tint(.haloAccent)
        .onAppear(perform: refreshSize)
        #if os(macOS)
        .frame(width: 460)
        .padding(.vertical, 8)
        #endif
    }

    private func refreshSize() {
        Task.detached(priority: .utility) {
            let bytes = CacheManager.size()
            await MainActor.run { cacheBytes = bytes }
        }
    }

    static var versionString: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }
}

/// iOS: Settings in a sheet with a Done button.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            SettingsView()
                .navigationTitle("Settings")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        .tint(.haloAccent)
    }
}

extension CameraDisplayMode {
    var label: String {
        switch self {
        case .layout: return "Cameras"
        case .sphere: return "360° view"
        }
    }
}
