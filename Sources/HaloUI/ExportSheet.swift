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
    /// Save to Photos: idle, saving, saved (button turns into a check), or failed (reason in the note).
    @State private var photos: PhotosSave = .idle
    private enum PhotosSave { case idle, saving, saved }
    @ObservedObject private var surround = SurroundViewMemory.shared

    private static let triggerWindow = (before: 10.0, after: 10.0)

    /// 360° exports need at least two of the four surround cameras.
    private var canExportSurround: Bool {
        recording.cameras.filter { surroundCameras.contains($0) }.count >= 2
    }

    var body: some View {
        NavigationStack {
            Form {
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
                    Picker("Cameras", selection: $layoutChoice) {
                        if recording.cameras.count > 1 { Text("All cameras").tag("all") }
                        ForEach(recording.cameras, id: \.self) { cam in Text(cam.displayName).tag(cam.rawValue) }
                        if canExportSurround {
                            Text("360° video (YouTube, VR, 360° players)").tag("sphere")
                            Text("360° view, as shown").tag("view")
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.inline)
                    if layoutChoice == "view" {
                        Toggle("Circle around the vehicle", isOn: $orbit).tint(.haloAmber)
                    }
                } header: {
                    Text("Cameras")
                } footer: {
                    if layoutChoice == "sphere" {
                        Text("A 3840 × 1920 video people can look around in: upload it to YouTube or open it in a 360° player. The sky above the cameras is dark.")
                    } else if layoutChoice == "view" {
                        Text("Exactly what the 360° view shows now, as a normal video" + (orbit ? ", slowly turning all the way around." : "."))
                    }
                }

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
            // Screenshot / test hook: open straight to the trim editor.
            if UserDefaults.standard.bool(forKey: "HaloExportTrim") { rangeChoice = "custom" }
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
            switch photos {
            case .idle:
                Button {
                    photos = .saving
                    note = nil
                    Task {
                        let (ok, message) = await Self.saveToPhotos(url)
                        withAnimation(.snappy) { photos = ok ? .saved : .idle }
                        if !ok { note = message }
                    }
                } label: {
                    Label("Save to Photos", systemImage: "photo.on.rectangle")
                }
            case .saving:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Saving to Photos…").foregroundStyle(.secondary)
                }
            case .saved:
                HStack {
                    Label("Saved to Photos", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    if let photosApp = URL(string: "photos-redirect://") {
                        Link("Open Photos", destination: photosApp).font(.callout)
                    }
                }
                .sensoryFeedback(.success, trigger: photos == .saved)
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

    /// The cameras the trim preview shows: the one being exported, or all of them.
    private var previewCameras: [CameraPosition] {
        if let cam = CameraPosition(rawValue: layoutChoice), recording.cameras.contains(cam) { return [cam] }
        return recording.cameras
    }

    /// Start and end of a trimmed export: drag the ends of the strip and watch the frame.
    @ViewBuilder private var trimControls: some View {
        TrimEditor(recording: recording, cameras: previewCameras, total: total, start: $trimStart, end: $trimEnd)
            .padding(.vertical, 4)
        HStack {
            Button("Start at Playhead") { trimStart = min(max(0, playhead), trimEnd - 1) }
            Button("End at Playhead") { trimEnd = max(min(total, playhead), trimStart + 1) }
            if let t = metadata?.triggerTime {
                Button("Around Trigger") { trimStart = max(0, t - 10); trimEnd = min(total, t + 10) }
            }
            Spacer()
        }
        .buttonStyle(.bordered).tint(.haloAmber).foregroundStyle(Color.haloAccent)
        .controlSize(.small)
    }

    private func resetIfDone() {
        if case .done = phase { phase = .choosing }
        photos = .idle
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
    static func saveToPhotos(_ url: URL) async -> (ok: Bool, message: String) {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return (false, "Halo needs permission to add videos. Turn it on in Settings › Halo › Photos.")
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
            }
            return (true, "Saved to Photos.")
        } catch {
            return (false, "Couldn't save to Photos: \(error.localizedDescription)")
        }
    }
    #endif
}
