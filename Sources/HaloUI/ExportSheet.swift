import HaloCore
import SwiftUI
#if os(iOS)
import Photos
#endif

/// Export a recording as one video (all cameras or one), then share or save it.
struct ExportSheet: View {
    let recording: Recording
    let metadata: RecordingMetadata?
    /// Where playback was when Export was opened (for "Start / End here").
    var playhead: Double = 0
    @Environment(\.dismiss) private var dismiss
    @State private var trimStart = 0.0
    @State private var trimEnd = 0.0

    private var total: Double { max(metadata?.totalDuration ?? 0, 0.1) }

    private enum Phase {
        case choosing
        case exporting(Double)
        case done(URL)
        case failed(String)
    }

    @State private var layoutChoice = "all"
    @State private var rangeChoice = "whole"
    @State private var showOverlay = true
    @State private var phase: Phase = .choosing
    @State private var exporter: (any RecordingExporter)?
    @State private var savingToFiles = false
    @State private var note: String?
    @State private var orbit = false
    @ObservedObject private var surround = SurroundViewMemory.shared

    private static let triggerWindow = (before: 10.0, after: 10.0)

    /// 360° exports need at least two of the four surround cameras.
    private var canExportSurround: Bool {
        recording.cameras.filter { surroundCameras.contains($0) }.count >= 2
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Cameras") {
                    Picker("Cameras", selection: $layoutChoice) {
                        if recording.cameras.count > 1 { Text("All cameras").tag("all") }
                        ForEach(recording.cameras, id: \.self) { cam in Text(cam.displayName).tag(cam.rawValue) }
                    }
                    .labelsHidden()
                    .pickerStyle(.inline)
                }
                if canExportSurround {
                    Section {
                        Picker("360°", selection: $layoutChoice) {
                            Text("360° video (YouTube, VR, 360° players)").tag("sphere")
                            Text("This view (360°)").tag("view")
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                        if layoutChoice == "view" {
                            Toggle("Circle around the vehicle", isOn: $orbit).tint(.haloAmber)
                        }
                    } header: {
                        Text("360°")
                    } footer: {
                        if layoutChoice == "sphere" {
                            Text("A 3840 × 1920 video people can look around in: upload it to YouTube or open it in a 360° player. The sky above the cameras is dark.")
                        } else if layoutChoice == "view" {
                            Text("Exactly what the 360° view shows now, as a normal video" + (orbit ? ", slowly turning all the way around." : "."))
                        }
                    }
                }
                Section("Length") {
                    Picker("Length", selection: $rangeChoice) {
                        Text("Whole clip" + (metadata.map { " (\(Format.duration($0.totalDuration)))" } ?? "")).tag("whole")
                        if metadata?.triggerTime != nil {
                            Text("20 seconds around the trigger").tag("trigger")
                        }
                        Text("Trim…").tag("custom")
                    }
                    .labelsHidden()
                    .pickerStyle(.inline)
                    if rangeChoice == "custom" {
                        trimControls
                    }
                    Toggle("Date, time and location bar", isOn: $showOverlay).tint(.haloAmber)
                        .disabled(layoutChoice == "sphere")
                }
                .disabled(isBusy)

                Section {
                    actionArea
                } footer: {
                    if let note { Text(note) }
                }

                Section {
                    ShareLink(items: originalFiles) {
                        Label("Share Original Camera Files (\(originalFiles.count))", systemImage: "doc.on.doc")
                    }
                } footer: {
                    Text("The unedited files from the drive, one per camera.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Export")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isBusy ? "Cancel" : "Done") {
                        exporter?.cancel()
                        dismiss()
                    }
                }
            }
        }
        .tint(.haloAccent)
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 560)
        #endif
        .onAppear {
            if recording.cameras.count == 1 { layoutChoice = recording.cameras[0].rawValue }
            // Start the trim around where playback was: 10 s either side, inside the clip.
            trimStart = max(0, min(playhead - 10, total - 1))
            trimEnd = min(total, trimStart + 20)
        }
        .onChange(of: trimStart) { _, _ in resetIfDone() }
        .onChange(of: trimEnd) { _, _ in resetIfDone() }
        .onChange(of: layoutChoice) { _, _ in resetIfDone() }
        .onChange(of: rangeChoice) { _, _ in resetIfDone() }
        .onChange(of: showOverlay) { _, _ in resetIfDone() }
        .onChange(of: orbit) { _, _ in resetIfDone() }
        .fileMover(isPresented: $savingToFiles, file: doneURL) { result in
            switch result {
            case .success: note = "Saved."; phase = .choosing
            case .failure(let error): note = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private var actionArea: some View {
        switch phase {
        case .choosing:
            Button(action: startExport) {
                Label("Export Video", systemImage: "film.stack")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(.haloAmber)
            .controlSize(.large)
        case .exporting(let p):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: p)
                Text("Exporting… \(Int(p * 100))%").font(.caption).foregroundStyle(.secondary)
            }
        case .done(let url):
            ShareLink(item: url) {
                Label("Share…", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(.haloAmber)
            .controlSize(.large)
            #if os(iOS)
            Button {
                Task { note = await Self.saveToPhotos(url) }
            } label: {
                Label("Save to Photos", systemImage: "photo.on.rectangle")
            }
            #endif
            Button { savingToFiles = true } label: {
                #if os(iOS)
                Label("Save to Files…", systemImage: "folder")
                #else
                Label("Save…", systemImage: "folder")
                #endif
            }
        case .failed(let message):
            Text(message).foregroundStyle(.red)
            Button("Try Again", action: startExport)
        }
    }

    private var isBusy: Bool {
        if case .exporting = phase { return true }
        return false
    }

    private var doneURL: URL? {
        if case .done(let url) = phase { return url }
        return nil
    }

    private var originalFiles: [URL] {
        recording.segments.flatMap { seg in seg.cameras.compactMap { seg.files[$0] } }
    }

    private var options: ExportOptions {
        var o = ExportOptions()
        if let cam = CameraPosition(rawValue: layoutChoice) { o.layout = .single(cam) } else { o.layout = .allCameras }
        switch rangeChoice {
        case "trigger": o.range = .aroundTrigger(before: Self.triggerWindow.before, after: Self.triggerWindow.after)
        case "custom": o.range = .custom(start: trimStart, end: trimEnd)
        default: o.range = .whole
        }
        o.showOverlay = showOverlay
        return o
    }

    /// Start and end of a trimmed export, as clock times on the clip.
    @ViewBuilder private var trimControls: some View {
        let clock = { (t: Double) in Format.clock(recording.floatingStart.addingTimeInterval(t)) }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Start").frame(width: 44, alignment: .leading)
                Slider(value: $trimStart, in: 0...total, step: 0.5) { Text("Start") }
                    .onChange(of: trimStart) { _, v in if trimEnd < v + 1 { trimEnd = min(total, v + 1) } }
                Text(clock(trimStart)).font(.caption.monospacedDigit()).frame(width: 84, alignment: .trailing)
            }
            HStack {
                Text("End").frame(width: 44, alignment: .leading)
                Slider(value: $trimEnd, in: 0...total, step: 0.5) { Text("End") }
                    .onChange(of: trimEnd) { _, v in if trimStart > v - 1 { trimStart = max(0, v - 1) } }
                Text(clock(trimEnd)).font(.caption.monospacedDigit()).frame(width: 84, alignment: .trailing)
            }
        }
        HStack {
            Button("Start Here") { trimStart = min(max(0, playhead), total - 1) }
            Button("End Here") { trimEnd = max(min(total, playhead), 1) }
            if let t = metadata?.triggerTime {
                Button("Around Trigger") { trimStart = max(0, t - 10); trimEnd = min(total, t + 10) }
            }
            Spacer()
            Text(Format.duration(trimEnd - trimStart)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .buttonStyle(.bordered).tint(.haloAmber).foregroundStyle(Color.haloAccent)
        .controlSize(.small)
    }

    private func resetIfDone() {
        if case .done = phase { phase = .choosing }
        note = nil
    }

    private func startExport() {
        note = nil
        let exporter: any RecordingExporter
        switch layoutChoice {
        case "sphere":
            exporter = SurroundExporter(recording: recording, metadata: metadata, kind: .sphere360,
                                        range: options.range, showOverlay: false)
        case "view":
            exporter = SurroundExporter(recording: recording, metadata: metadata,
                                        kind: .view(surround.viewState, orbit: orbit),
                                        range: options.range, showOverlay: showOverlay)
        default:
            exporter = ClipExporter(recording: recording, metadata: metadata, options: options)
        }
        self.exporter = exporter
        phase = .exporting(0)
        Task {
            do {
                let url = try await exporter.export { p in
                    if case .exporting = phase { phase = .exporting(p) }
                }
                phase = .done(url)
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                note = "Ready · \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))"
            } catch is CancellationError {
                phase = .choosing
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    #if os(iOS)
    static func saveToPhotos(_ url: URL) async -> String {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return "Halo needs permission to add videos. Turn it on in Settings › Halo › Photos."
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
            }
            return "Saved to Photos."
        } catch {
            return "Couldn't save to Photos: \(error.localizedDescription)"
        }
    }
    #endif
}
