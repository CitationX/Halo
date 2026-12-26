#if os(macOS)
import AppKit
import HaloCore
import HaloRender
import SwiftUI
import UniformTypeIdentifiers

/// Camera Calibration window (Mac): print the QR marker kit, pick a clip recorded with the markers
/// around the vehicle, find them and solve every camera, check before / after, then save or share.
public struct CalibrationWindow: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var store = ProfileStore.shared

    @State private var vehicle = "R2"
    @State private var markerMM = MarkerKit.defaultMarkerMM
    @State private var lengthCM = 472.2
    @State private var widthCM = 186.0
    @State private var recordingID: String?

    @State private var frames: [CameraPosition: [CGImage]] = [:]
    @State private var running = false
    @State private var progress = 0.0
    @State private var status: String?
    @State private var result: MarkerSolver.Result?
    @State private var observations: [MarkerObservation] = []

    @State private var preview = Preview.cameras
    @State private var yaw: Double = 45
    @State private var after = true
    @State private var stitched: CGImage?
    @State private var profileName = ""
    @State private var savedMessage: String?
    @State private var exporting = false
    @State private var exportDoc = CalibrationDocument(data: Data())
    @State private var kitDoc = PDFDoc(data: Data())
    @State private var savingKit = false

    enum Preview: String, CaseIterable { case cameras = "Cameras", stitched = "360°" }

    public init() {}

    private var start: VehicleProfile { VehicleProfile.named(vehicle) }
    private var candidates: [Recording] {
        library.recordings.filter { r in
            r.cameras.filter { [.frontCenter, .rearCenter, .sideLeft, .sideRight].contains($0) }.count >= 2
        }
    }
    private var selected: Recording? { candidates.first { $0.id == recordingID } }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 340)
            Divider()
            previewArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 1000, minHeight: 640)
        .onAppear { resetBox(); if recordingID == nil { recordingID = candidates.first?.id } }
        .task {
            // Testing / screenshots: "-HaloCalibrationAutoSolve YES" solves the first clip once it's loaded.
            guard UserDefaults.standard.bool(forKey: "HaloCalibrationAutoSolve") else { return }
            for _ in 0..<40 where candidates.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            recordingID = recordingID ?? candidates.first?.id
            if let v = UserDefaults.standard.string(forKey: "HaloCalibrationVehicle") { vehicle = v }
            try? await Task.sleep(for: .milliseconds(300))
            await solve()
        }
        .onChange(of: vehicle) { _, _ in resetBox(); result = nil; stitched = nil }
        .onChange(of: recordingID) { _, _ in frames = [:]; result = nil; stitched = nil; status = nil }
        .fileExporter(isPresented: $exporting, document: exportDoc, contentType: .haloCalibration,
                      defaultFilename: (profileName.isEmpty ? "\(vehicle) markers" : profileName) + ".halocal") { _ in }
        .fileExporter(isPresented: $savingKit, document: kitDoc, contentType: .pdf,
                      defaultFilename: "Halo Calibration Kit \(vehicle).pdf") { r in
            if case .success(let url) = r { NSWorkspace.shared.open(url) }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        Form {
            Section("1 · Print the kit") {
                Picker("Vehicle", selection: $vehicle) {
                    ForEach(VehicleProfile.all) { Text($0.name).tag($0.id) }
                }
                LabeledContent("QR size") {
                    HStack(spacing: 4) {
                        TextField("", value: $markerMM, format: .number).frame(width: 60).multilineTextAlignment(.trailing)
                        Text("mm")
                    }
                }
                Button("Save Calibration Kit PDF…") {
                    kitDoc = PDFDoc(data: MarkerKit.pdf(vehicle: vehicle, markerMM: markerMM))
                    savingKit = true
                }
                Text("Print at 100% (Actual size) on US Letter. Each code spans two sheets: cut sheet A on its line and butt it to sheet B. Page 1 shows where each marker goes.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("2 · The clip with the markers") {
                if candidates.isEmpty {
                    Text("Open the drive with your marker clip in the main window first (File › Open Drive…).")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Picker("Clip", selection: $recordingID) {
                        ForEach(candidates) { r in
                            Text(clipLabel(r)).tag(Optional(r.id))
                        }
                    }
                }
                LabeledContent("FRONT to REAR line") { measure($lengthCM) }
                LabeledContent("LEFT to RIGHT line") { measure($widthCM) }
                Text("As you measured them on the ground. Defaults are \(vehicle)'s published length and tyre width.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("3 · Solve") {
                Button {
                    Task { await solve() }
                } label: {
                    Label(running ? "Working…" : "Find Markers & Solve", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(.haloAmber)
                .disabled(running || selected == nil)
                if running { ProgressView(value: progress) }
                if let status { Text(status).font(.callout) }
                if let r = result {
                    ForEach([CameraPosition.frontCenter, .rearCenter, .sideLeft, .sideRight], id: \.self) { cam in
                        let seen = r.markersSeen[cam] ?? []
                        LabeledContent(cam.displayName) {
                            Text(seen.count >= 2
                                 ? String(format: "%d markers · %.1f px", seen.count, r.rms[cam] ?? 0)
                                 : "\(seen.count) marker\(seen.count == 1 ? "" : "s") · not solved")
                                .monospacedDigit()
                                .foregroundStyle(seen.count >= 2 ? Color.primary : Color.orange)
                        }
                    }
                    ForEach(r.warnings, id: \.self) { w in
                        Label(w, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }

            if result != nil {
                Section("4 · Save") {
                    TextField("Name", text: $profileName, prompt: Text("\(vehicle) markers"))
                    Button("Save as Profile and Use It") {
                        guard let p = result?.profile else { return }
                        let name = profileName.isEmpty ? "\(vehicle) markers" : profileName
                        store.add(p, name: name, source: "Marker kit")
                        savedMessage = "Saved “\(name)”. The 360° view uses it now."
                    }
                    Button("Export .halocal…") {
                        guard let p = result?.profile,
                              let data = try? p.calibrationJSON(name: profileName.isEmpty ? "\(vehicle) markers" : profileName,
                                                                method: "printed markers") else { return }
                        exportDoc = CalibrationDocument(data: data)
                        exporting = true
                    }
                    if let savedMessage { Text(savedMessage).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func clipLabel(_ r: Recording) -> String {
        FloatingTime.formatter("MMM d, h:mm:ss a").string(from: r.floatingStart) + " · " + r.category.rawValue
    }

    private func measure(_ value: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            TextField("", value: value, format: .number.precision(.fractionLength(0...1))).frame(width: 70).multilineTextAlignment(.trailing)
            Text("cm")
        }
    }

    private func resetBox() {
        let b = MarkerLayout.box[vehicle] ?? MarkerLayout.box["R1S"]!
        lengthCM = (b.length * 1000).rounded() / 10
        widthCM = (b.halfWidth * 2000).rounded() / 10
    }

    // MARK: Preview

    private var previewArea: some View {
        VStack(spacing: 10) {
            HStack {
                Picker("", selection: $preview) {
                    ForEach(Preview.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                Spacer()
                if preview == .stitched {
                    Picker("", selection: $after) {
                        Text("Before").tag(false)
                        Text("After").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 160)
                    .disabled(result == nil)
                    Slider(value: $yaw, in: -180...180) { Text("Look") }.frame(width: 200)
                }
            }
            Group {
                if frames.isEmpty {
                    ContentUnavailableView("No clip loaded", systemImage: "qrcode",
                                           description: Text("Pick the clip recorded with the markers around the vehicle, then Find Markers & Solve."))
                } else if preview == .cameras {
                    cameraGrid
                } else if let stitched {
                    Image(decorative: stitched, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if preview == .cameras && !frames.isEmpty {
                HStack(spacing: 16) {
                    Label("Found", systemImage: "square").foregroundStyle(.green)
                    Label("Where the solved cameras put it", systemImage: "square").foregroundStyle(.red)
                }
                .font(.caption)
            }
        }
        .padding(14)
        .onChange(of: preview) { _, _ in renderStitched() }
        .onChange(of: after) { _, _ in renderStitched() }
        .onChange(of: yaw) { _, _ in renderStitched() }
    }

    private var cameraGrid: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow { cameraTile(.frontCenter); cameraTile(.sideRight) }
            GridRow { cameraTile(.sideLeft); cameraTile(.rearCenter) }
        }
    }

    private func cameraTile(_ cam: CameraPosition) -> some View {
        Group {
            if let img = frames[cam]?.first {
                Image(decorative: img, scale: 1)
                    .resizable()
                    .aspectRatio(CGFloat(img.width) / CGFloat(img.height), contentMode: .fit)
                    .overlay {
                        Canvas { ctx, size in
                            let sx = size.width / CGFloat(img.width), sy = size.height / CGFloat(img.height)
                            func path(_ pts: [SIMD2<Double>]) -> Path {
                                var p = Path()
                                for (i, q) in pts.enumerated() {
                                    let pt = CGPoint(x: CGFloat(q.x) * sx, y: CGFloat(q.y) * sy)
                                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                                }
                                p.closeSubpath()
                                return p
                            }
                            for o in observations where o.camera == cam {
                                ctx.stroke(path(o.corners), with: .color(.green), lineWidth: 2)
                                ctx.draw(Text("\(o.marker)").font(.caption.bold()).foregroundColor(.yellow),
                                         at: CGPoint(x: CGFloat(o.corners[0].x) * sx, y: CGFloat(o.corners[0].y) * sy - 8))
                                if let r = result, let model = Self.model(cam, r.profile, img), let m = r.markers[o.marker] {
                                    let world = MarkerLayout.corners(center: SIMD2(m.x, m.y), size: markerMM / 1000, yaw: m.z)
                                    let pts = world.compactMap { model.project($0) }
                                    if pts.count == 4 { ctx.stroke(path(pts), with: .color(.red), lineWidth: 1) }
                                }
                            }
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        Text(cam.displayName).font(.caption.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.55), in: Capsule()).foregroundStyle(.white).padding(6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Color.black.opacity(0.1).overlay(Text("No \(cam.displayName) camera").foregroundStyle(.secondary))
            }
        }
    }

    static func model(_ cam: CameraPosition, _ p: VehicleProfile, _ img: CGImage) -> FisheyeCamera? {
        guard let pose = p.cameras[cam] else { return nil }
        let sc = Double(img.width) / 960
        return FisheyeCamera(camera: cam, yaw: Double(pose.yaw), pitch: Double(pose.pitch), roll: Double(pose.roll),
                             position: SIMD3(Double(pose.position.x), Double(pose.position.y), Double(pose.position.z)),
                             focal: Double(pose.focalAt960 ?? p.focalAt960) * sc, cubic: Double(pose.cubic ?? p.cubic),
                             center: SIMD2(Double(pose.principalPoint.x), Double(pose.principalPoint.y)) * sc,
                             size: SIMD2(Double(img.width), Double(img.height)))
    }

    private func renderStitched() {
        guard preview == .stitched, !frames.isEmpty else { return }
        let profile = (after ? result?.profile : nil) ?? start
        let stills = frames.compactMapValues(\.first)
        let view = SphereViewState(yaw: Float(yaw), pitch: -25, fov: 100)
        Task.detached(priority: .userInitiated) {
            var s = SurroundSettings()
            s.profile = profile
            s.seamSharpness = 14   // hard seams: misalignment is easy to see
            guard let device = MTLCreateSystemDefaultDevice(), let r = SphereRenderer(device: device) else { return }
            let img = r.image(from: stills, view: view, settings: s)
            await MainActor.run { stitched = img }
        }
    }

    // MARK: Solve

    private func solve() async {
        guard let rec = selected, let seg = rec.segments.first else { return }
        running = true; progress = 0; result = nil; observations = []; savedMessage = nil
        status = "Reading frames…"
        var got: [CameraPosition: [CGImage]] = [:]
        for (cam, url) in seg.files where [.frontCenter, .rearCenter, .sideLeft, .sideRight].contains(cam) {
            got[cam] = await MarkerDetector.frames(from: url, at: [1.0, 2.5, 4.0, 5.5, 7.0])
        }
        frames = got
        status = "Finding markers…"
        let start = self.start, mm = markerMM
        let positions = MarkerLayout.positions(vehicle: vehicle, length: lengthCM / 100, halfWidth: widthCM / 200)
        let out = await Task.detached(priority: .userInitiated) {
            MarkerDetector.calibrate(frames: got, start: start, markerPositions: positions, markerSize: mm / 1000,
                                     progress: { p in Task { @MainActor in progress = p } })
        }.value
        running = false
        guard let (r, obs) = out else { status = "Couldn't read this clip."; return }
        result = r
        observations = obs
        let solved = r.markersSeen.values.filter { $0.count >= 2 }.count
        status = "Found \(obs.count) marker sightings; solved \(solved) of 4 cameras."
        if profileName.isEmpty { profileName = "\(vehicle) markers" }
        renderStitched()
    }
}

/// The kit PDF for the save panel.
struct PDFDoc: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
#endif
