import AVFoundation
import CoreVideo
import HaloCore
import HaloRender
import MetalKit
import SwiftUI

/// Live 360° view: pulls the newest frame from each camera's player and renders the surround view.
struct SphereVideoView {
    let players: [CameraPosition: AVPlayer]
    @Binding var viewState: SphereViewState
    let settings: SurroundSettings
    /// Measure the scenery distance at each corner from the video and use it (Adjust > Automatic).
    var autoDistance = false
    /// Single tap on the video (touch devices): show / hide the on-screen controls.
    var onTap: () -> Void = {}
    /// The user started dragging or pinching.
    var onInteract: () -> Void = {}

    func makeCoordinator() -> SphereCoordinator { SphereCoordinator() }

    fileprivate func makeView(_ c: SphereCoordinator) -> SphereMTKView {
        let view = SphereMTKView(frame: .zero, device: c.device)
        #if os(iOS)
        view.onTap = onTap
        view.onInteract = onInteract
        #endif
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.delegate = c
        let binding = $viewState
        view.onChange = { [weak c] change in
            guard let c else { return }
            change(&c.viewState)
            c.viewState.clamp()
            let state = c.viewState
            DispatchQueue.main.async { binding.wrappedValue = state }
        }
        return view
    }

    fileprivate func update(_ c: SphereCoordinator) {
        c.attach(players)
        c.viewState = viewState
        c.settings = settings
        c.autoDistance = autoDistance
    }
}

#if os(macOS)
extension SphereVideoView: NSViewRepresentable {
    func makeNSView(context: Context) -> SphereMTKView { makeView(context.coordinator) }
    func updateNSView(_ view: SphereMTKView, context: Context) { update(context.coordinator) }
    static func dismantleNSView(_ view: SphereMTKView, coordinator: SphereCoordinator) {
        view.delegate = nil
        coordinator.detachAll()
    }
}

final class SphereMTKView: MTKView {
    /// Called with a function that edits the view state (drag, zoom, reset).
    var onChange: ((_ edit: (inout SphereViewState) -> Void) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onChange? { $0 = SphereViewState(yaw: $0.yaw) }   // level the view and reset zoom
        }
        NSCursor.closedHand.push()
    }

    override func mouseUp(with event: NSEvent) { NSCursor.pop() }

    override func mouseDragged(with event: NSEvent) {
        let h = max(bounds.height, 1)
        onChange? { s in
            // Grab-the-world: dragging right turns the view left.
            let degreesPerPoint = s.fov / Float(h)
            s.yaw -= Float(event.deltaX) * degreesPerPoint
            s.pitch += Float(event.deltaY) * degreesPerPoint
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let dy = Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 1 : 8)
        onChange? { $0.fov *= exp(-dy * 0.01) }
    }

    override func magnify(with event: NSEvent) {
        onChange? { $0.fov /= Float(1 + event.magnification) }
    }
}
#else
extension SphereVideoView: UIViewRepresentable {
    func makeUIView(context: Context) -> SphereMTKView { makeView(context.coordinator) }
    func updateUIView(_ view: SphereMTKView, context: Context) { update(context.coordinator) }
    static func dismantleUIView(_ view: SphereMTKView, coordinator: SphereCoordinator) {
        view.delegate = nil
        coordinator.detachAll()
    }
}

final class SphereMTKView: MTKView {
    /// Called with a function that edits the view state (drag, zoom, reset).
    var onChange: ((_ edit: (inout SphereViewState) -> Void) -> Void)?
    var onTap: () -> Void = {}
    var onInteract: () -> Void = {}
    private var lastPan: CGPoint = .zero
    private var lastPinch: CGFloat = 1

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(level))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        // A single tap waits until it's clearly not a double tap.
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func tapped() { onTap() }

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        if g.state == .began { lastPan = .zero; onInteract() }
        let dx = t.x - lastPan.x, dy = t.y - lastPan.y
        lastPan = t
        let h = max(bounds.height, 1)
        onChange? { s in
            // Grab-the-world: dragging right turns the view left.
            let degreesPerPoint = s.fov / Float(h)
            s.yaw -= Float(dx) * degreesPerPoint
            s.pitch += Float(dy) * degreesPerPoint
        }
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        if g.state == .began { lastPinch = 1; onInteract() }
        let step = g.scale / lastPinch
        lastPinch = g.scale
        onChange? { $0.fov /= Float(step) }
    }

    @objc private func level() {
        onChange? { $0 = SphereViewState(yaw: $0.yaw) }
    }
}
#endif

final class SphereCoordinator: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let renderer: SphereRenderer
    private var textureCache: CVMetalTextureCache?
    private var outputs: [CameraPosition: (item: AVPlayerItem, output: AVPlayerItemVideoOutput)] = [:]
    private var frames: [CameraPosition: CVMetalTexture] = [:]
    /// The pixel buffers behind `frames`, for measuring the scenery distance.
    private var buffers: [CameraPosition: CVPixelBuffer] = [:]

    var viewState = SphereViewState()
    var settings = SurroundSettings()
    var autoDistance = false {
        didSet { if autoDistance != oldValue { restartMeasuring() } }
    }
    private var measuring = false
    private var lastMeasure: CFTimeInterval = 0
    private var lastMeasured: [CameraPosition: UnsafeMutableRawPointer] = [:]
    /// The scenery distance is measured once per recording, at the start, then kept for the whole clip.
    private var measuredOnce = false
    /// Distance per corner from that measurement; nil = unsure there (uses the "When unsure" setting).
    private var measured: [Float?] = []
    private var attempts = 0
    private static let maxAttempts = 3

    private func restartMeasuring() {
        measured = []
        measuredOnce = false
        attempts = 0
        lastMeasured = [:]
    }

    override init() {
        device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        renderer = SphereRenderer(device: device)!
        super.init()
        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
    }

    /// Adds a video output to each camera's current item (and drops outputs from old items).
    func attach(_ players: [CameraPosition: AVPlayer]) {
        for (cam, entry) in outputs where players[cam]?.currentItem !== entry.item {
            entry.item.remove(entry.output)
            outputs[cam] = nil
            frames[cam] = nil
            buffers[cam] = nil
            restartMeasuring()   // new recording: measure again at its start
        }
        for (cam, player) in players where SphereRenderer.cameraOrder.contains(cam) {
            guard outputs[cam] == nil, let item = player.currentItem else { continue }
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
            item.add(output)
            outputs[cam] = (item, output)
        }
    }

    func detachAll() {
        for entry in outputs.values { entry.item.remove(entry.output) }
        outputs = [:]
        frames = [:]
        buffers = [:]
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        pullFrames()
        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        var textures: [CameraPosition: MTLTexture] = [:]
        for (cam, f) in frames { if let t = CVMetalTextureGetTexture(f) { textures[cam] = t } }
        let size = view.drawableSize
        var settings = self.settings
        if autoDistance {
            measureIfDue()
            let d = (0..<4).map { $0 < measured.count ? measured[$0] ?? settings.groundRadius : settings.groundRadius }
            settings.sceneryCorners = SIMD4(d[0], d[1], d[2], d[3])
        }
        renderer.encode(into: encoder, textures: textures, view: viewState, settings: settings,
                        aspect: Float(size.width / max(size.height, 1)))
        encoder.endEncoding()
        let inFlight = frames   // keep the video frames alive until the GPU is done with them
        buffer.addCompletedHandler { _ in _ = inFlight }
        buffer.present(drawable)
        buffer.commit()
    }

    private func pullFrames() {
        guard let cache = textureCache else { return }
        let now = CACurrentMediaTime()
        // One moment for every camera: the front camera's clock (or any camera's). Asking each
        // output for its own time let a camera that fell a frame behind stay behind, which at
        // highway speed draws passing trucks and cliffs twice at the seams.
        let clock = outputs[.frontCenter] ?? outputs.values.first
        guard let shared = clock?.output.itemTime(forHostTime: now), shared.isValid else { return }
        for (cam, entry) in outputs {
            let t = shared
            if frames[cam] != nil, !entry.output.hasNewPixelBuffer(forItemTime: t) { continue }
            guard let pb = entry.output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) else { continue }
            var tex: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm,
                                                      CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), 0, &tex)
            if let tex {
                if frames[cam] == nil { debugLog("sphere: first frame from \(cam.rawValue) \(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))") }
                frames[cam] = tex
                buffers[cam] = pb
            }
        }
    }

    /// Once, at the start of a recording: measure how far the scenery is at each corner, in the
    /// background. If every corner comes out unsure, try again on a later frame (up to 3 times, about
    /// half a second apart), then keep what was found for the rest of the clip.
    private func measureIfDue() {
        let now = CACurrentMediaTime()
        guard !measuredOnce, !measuring, now - lastMeasure > 0.5, buffers.count >= 2 else { return }
        let ids = buffers.mapValues { Unmanaged.passUnretained($0).toOpaque() }
        guard ids != lastMeasured else { return }
        measuring = true
        lastMeasure = now
        lastMeasured = ids
        let snapshot = buffers, profile = settings.profile, eye = settings.eyeHeight
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let lumas = snapshot.compactMapValues { LumaImage(pixelBuffer: $0) }
            let e = SceneryDistance.estimate(frames: lumas, profile: profile, eyeHeight: eye)
            DispatchQueue.main.async {
                guard let self else { return }
                self.measuring = false
                self.attempts += 1
                let sure = e.distances.contains { $0 != nil }
                if sure || self.attempts >= Self.maxAttempts {
                    self.measured = e.distances
                    self.measuredOnce = true
                }
            }
        }
    }
}

// MARK: - The 360° screen with its controls

struct SphereScreen: View {
    /// Where the recording was made, for the address label above the controls.
    var location: Coordinate? = nil
    @EnvironmentObject private var player: SyncedPlayer
    @ObservedObject private var store = ProfileStore.shared
    @State private var viewState = SphereViewState()
    @State private var showAdjust = false

    @AppStorage("surround.groundRadius") private var groundRadius: Double = 14
    @AppStorage("surround.seamSharpness") private var seamSharpness: Double = 4
    @AppStorage("surround.eyeHeight") private var eyeHeight: Double = 1.6
    @AppStorage("surround.autoDistance") private var autoDistance = true
    @State private var importingCalibration = false
    @State private var exportingCalibration = false
    @State private var exportDocument = CalibrationDocument(data: Data())
    @State private var calibrationMessage: String?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    /// While fine-tuning: the profile being edited (shown live) and which custom profile it belongs to.
    @State private var draft: VehicleProfile?
    @State private var draftOwner: UUID?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var settings: SurroundSettings {
        var s = SurroundSettings()
        s.profile = draft ?? store.activeProfile
        s.groundRadius = Float(groundRadius)
        // Hard seams while fine-tuning, so any mismatch is easy to see.
        s.seamSharpness = draft != nil ? 14 : Float(seamSharpness)
        s.eyeHeight = Float(eyeHeight)
        return s
    }

    /// iPad, unfolded phones and the Mac show Adjust and Fine-tune beside the video (the video narrows
    /// instead of being covered); a phone shows Adjust as a half-height sheet with the video still usable.
    private var usesSidePanel: Bool {
        #if os(iOS)
        return sizeClass != .compact
        #else
        return true
        #endif
    }

    var body: some View {
        HStack(spacing: 8) {
            videoArea
            if usesSidePanel && (showAdjust || draft != nil) {
                sidePanel
                    .frame(width: 340)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: showAdjust)
        .animation(.snappy(duration: 0.25), value: draft != nil)
    }

    /// The panel beside the video: Fine-tune while editing, otherwise Adjust.
    @ViewBuilder private var sidePanel: some View {
        if draft != nil {
            ScrollView { editor }
                .scrollBounceBehavior(.basedOnSize)
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text("Adjust 360° View").font(.headline)
                    Spacer()
                    Button { showAdjust = false } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
                adjustPanel
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var videoArea: some View {
        SphereVideoView(players: player.players, viewState: $viewState, settings: settings,
                        autoDistance: autoDistance && draft == nil,
                        onTap: { controlsVisible ? hideControls() : showControls() },
                        onInteract: { if !showAdjust { hideControls() } })
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .topTrailing) {
                HeadingIndicator(yaw: viewState.yaw)
                    .opacity(controlsVisible ? 1 : 0.6)
                    .padding(10)
            }
            .overlay(alignment: .bottom) {
                if draft == nil && controlsVisible {
                    controls.padding(10).transition(.opacity)
                }
            }
            .onAppear {
                if showHint { hintViews += 1 }
                showControls()
            }
            .onChange(of: showAdjust) { _, open in if !open { showControls() } }
            // Remember what's on screen, for Export > "This view".
            .onChange(of: viewState, initial: true) { _, v in SurroundViewMemory.shared.viewState = v }
            // A people marker was tapped: turn to face the camera that saw them.
            .onReceive(CameraFocusRequest.shared.$serial.dropFirst()) { _ in
                guard let cam = CameraFocusRequest.shared.camera, let yaw = Self.yaw(facing: cam) else { return }
                turn(to: yaw)
                showControls()
            }
            .overlay(alignment: editorAlignment) {
                if draft != nil && !usesSidePanel { editor.padding(10) }
            }
            .onChange(of: draft != nil) { _, editing in store.isFineTuning = editing }
            .onDisappear { store.isFineTuning = false }
            .task {
                // Launch with "-HaloOpenFineTune YES" to open the editor straight away (screenshots, testing).
                if UserDefaults.standard.bool(forKey: "HaloOpenFineTune"), draft == nil {
                    try? await Task.sleep(for: .seconds(1))
                    beginFineTune()
                }
                // "-HaloOpenAdjust YES" opens the Adjust panel (screenshots, testing).
                if UserDefaults.standard.bool(forKey: "HaloOpenAdjust") {
                    try? await Task.sleep(for: .seconds(1.5))
                    showAdjust = true
                }
            }
            .fileImporter(isPresented: $importingCalibration, allowedContentTypes: [.haloCalibration, .json]) { result in
                switch result {
                case .success(let url):
                    calibrationMessage = store.importFile(url)
                    showAdjust = true
                case .failure(let error):
                    calibrationMessage = error.localizedDescription
                }
            }
            .fileExporter(isPresented: $exportingCalibration, document: exportDocument, contentType: .haloCalibration,
                          defaultFilename: (store.activeCustom?.name ?? "calibration") + ".halocal") { result in
                if case .failure(let error) = result { calibrationMessage = error.localizedDescription }
            }
            .alert("Rename profile", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Rename") { if let id = store.activeCustom?.id { store.rename(id, to: newName) } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete “\(store.activeCustom?.name ?? "")”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Profile", role: .destructive) {
                    if let id = store.activeCustom?.id { store.delete(id) }
                }
            } message: {
                Text("The 360° view goes back to the built-in calibration. Export it first if you may want it again.")
            }
            .overlay(alignment: .topLeading) {
                if showHint && controlsVisible && draft == nil {
                    Text(Self.hint)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.45), in: Capsule())
                        .padding(10)
                        .transition(.opacity)
                }
            }
    }

    // MARK: Showing and hiding the on-screen controls

    /// How many times the gesture hint has been shown; it stops after a few.
    @AppStorage("surround.hintViews") private var hintViews = 0
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?

    private var showHint: Bool {
        #if os(macOS)
        return true
        #else
        return hintViews <= 3
        #endif
    }

    /// On touch devices the controls cover the video, so they fade out after a few seconds
    /// and come back with a tap. On the Mac they stay.
    private func showControls() {
        withAnimation(.easeOut(duration: 0.2)) { controlsVisible = true }
        #if os(iOS)
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !showAdjust, draft == nil else { return }
            withAnimation(.easeIn(duration: 0.35)) { controlsVisible = false }
        }
        #endif
    }

    private func hideControls() {
        #if os(iOS)
        hideTask?.cancel()
        withAnimation(.easeIn(duration: 0.25)) { controlsVisible = false }
        #endif
    }

    #if os(macOS)
    static let hint = "Drag to look around · scroll to zoom · double-click to level"
    #else
    static let hint = "Drag to look around · pinch to zoom · double-tap to level"
    #endif

    /// Which way to look to see what a camera sees.
    static func yaw(facing cam: CameraPosition) -> Float? {
        switch cam {
        case .frontCenter: return 0
        case .sideRight: return 90
        case .rearCenter: return 180
        case .sideLeft: return -90
        case .gearGuard: return nil
        }
    }

    @State private var turnTask: Task<Void, Never>?

    /// Turn the view smoothly (the shortest way round) to `yaw`, level with the road.
    private func turn(to yaw: Float) {
        turnTask?.cancel()
        let startYaw = viewState.yaw, startPitch = viewState.pitch
        var delta = (yaw - startYaw).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        turnTask = Task { @MainActor in
            let steps = 24   // about 0.4 s
            for i in 1...steps {
                if Task.isCancelled { return }
                let t = Float(i) / Float(steps), e = t * t * (3 - 2 * t)   // ease in and out
                viewState.yaw = startYaw + delta * e
                viewState.pitch = startPitch + (-15 - startPitch) * e
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private var controls: some View {
        // Full labels when there's room; a narrower video (panel open, iPad portrait) gets an icon-only Adjust.
        ViewThatFits(in: .horizontal) {
            controlBar(iconOnlyAdjust: false)
            controlBar(iconOnlyAdjust: true)
        }
        // Phone: a half-height sheet, the video stays visible and usable above it.
        .sheet(isPresented: Binding(get: { showAdjust && !usesSidePanel }, set: { showAdjust = $0 })) {
            adjustPanel
                .presentationDetents([.fraction(0.5), .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.5)))
        }
    }

    private func controlBar(iconOnlyAdjust: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach([("Front", Float(0)), ("Right", 90), ("Rear", 180), ("Left", -90)], id: \.0) { name, yaw in
                Button(name) {
                    turn(to: yaw)
                    showControls()
                }
            }
            Divider().frame(height: 16)
            Button { showAdjust.toggle() } label: {
                if iconOnlyAdjust {
                    Image(systemName: "slider.horizontal.3").accessibilityLabel("Adjust")
                } else {
                    Label("Adjust", systemImage: "slider.horizontal.3")
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
        .buttonStyle(.bordered).tint(.haloAmber).foregroundStyle(Color.haloAccent)
        .controlSize(.small)
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var adjustPanel: some View {
        Form {
            if let c = store.activeCustom {
                // Easy to miss: a custom profile is a frozen copy, so built-in calibration updates skip it.
                Section {
                    Label {
                        Text("You're using your own profile, “\(c.name)”. Calibration improvements in new versions of Halo don't apply to it.")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.haloAmber)
                    }
                    Button {
                        store.activeID = ProfileStore.builtinID(c.vehicleID)
                    } label: {
                        Label("Use Built-in \(c.vehicleID)", systemImage: "arrow.uturn.backward.circle")
                    }
                }
            }
            Section {
                Picker("Profile", selection: $store.activeID) {
                    Section("Built-in") {
                        ForEach(VehicleProfile.all) { p in
                            Text(p.calibrated ? p.name : "\(p.name) (estimated)").tag(ProfileStore.builtinID(p.id))
                        }
                    }
                    if !store.custom.isEmpty {
                        Section("Your profiles") {
                            ForEach(store.custom) { c in
                                Text(c.name).tag(c.id.uuidString)
                            }
                        }
                    }
                }
                .tint(Color.haloValue)
                Button {
                    showAdjust = false
                    beginFineTune()
                } label: {
                    Label("Fine-tune Alignment…", systemImage: "scope")
                }
                Button {
                    showAdjust = false
                    importingCalibration = true
                } label: {
                    Label("Import Calibration File…", systemImage: "square.and.arrow.down")
                }
                if let c = store.activeCustom {
                    Button {
                        newName = c.name
                        showAdjust = false
                        renaming = true
                    } label: { Label("Rename…", systemImage: "pencil") }
                    Button {
                        if let data = store.exportData(c.id) {
                            exportDocument = CalibrationDocument(data: data)
                            showAdjust = false
                            exportingCalibration = true
                        }
                    } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                    Button {
                        store.duplicateActive()
                    } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                    Button(role: .destructive) {
                        showAdjust = false
                        confirmDelete = true
                    } label: { Label("Delete Profile…", systemImage: "trash") }
                }
            } header: {
                Text("Camera calibration")
            } footer: {
                Text(profileFooter)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Automatic scenery distance", isOn: $autoDistance).tint(.haloAmber)
                logSlider(autoDistance ? "When unsure" : "Scenery distance", $groundRadius, 5...1000)
                slider("Viewpoint height", $eyeHeight, 0.8...3.0, "%.1f m")
                slider("Seam sharpness", $seamSharpness, 1...12, "%.0f")
            } header: {
                Text("View")
            } footer: {
                Text(autoDistance
                     ? "Halo measures how far the scenery is at each corner of the vehicle, so distant mountains and nearby cars both line up. Where it can't tell (open sky, night), it uses the distance above."
                     : "How far away scenery is drawn. Short suits parking lots and city streets; long suits open highways with distant mountains.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Reset to defaults") {
                groundRadius = 14; seamSharpness = 4; eyeHeight = 1.6; autoDistance = true
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var profileFooter: String {
        if let message = calibrationMessage { return message }
        if let c = store.activeCustom {
            return "\(c.source) · changed \(c.modified.formatted(date: .abbreviated, time: .shortened))"
        }
        if !store.activeProfile.calibrated {
            return "Estimated: this model isn't calibrated yet, so seams may not line up. Fine-tune it, or calibrate your own vehicle with the printed markers (Mac app)."
        }
        return "Fine-tune makes your own copy to adjust. Import adds a calibration.json from the printed-marker kit."
    }

    // MARK: Fine-tuning

    private var editorAlignment: Alignment {
        #if os(iOS)
        if sizeClass == .compact { return .bottom }
        #endif
        return .trailing
    }

    /// Starts fine-tuning. A built-in profile is copied first, so the original stays untouched.
    private func beginFineTune() {
        calibrationMessage = nil
        if store.activeCustom == nil { store.duplicateActive() }
        guard let c = store.activeCustom, let p = c.profile else { return }
        draftOwner = c.id
        draft = p
    }

    private var editor: some View {
        CalibrationEditor(
            name: store.activeCustom?.name ?? "",
            draft: Binding(get: { draft ?? store.activeProfile }, set: { draft = $0 }),
            original: store.activeCustom?.profile ?? store.activeProfile,
            onLookAt: { yaw in withAnimation { viewState.yaw = yaw; viewState.pitch = -20 } },
            onCancel: { draft = nil; draftOwner = nil },
            onSave: {
                if let id = draftOwner, let d = draft { store.update(id, with: d) }
                draft = nil
                draftOwner = nil
            })
    }

    /// Distance slider on a log scale: fine steps near the truck, still reaching far scenery.
    private func logSlider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        let logValue = Binding<Double>(
            get: { log(min(max(value.wrappedValue, range.lowerBound), range.upperBound)) },
            set: { value.wrappedValue = (exp($0) / (exp($0) < 30 ? 1 : 5)).rounded() * (exp($0) < 30 ? 1 : 5) })
        return LabeledContent {
            HStack {
                Slider(value: logValue, in: log(range.lowerBound)...log(range.upperBound))
                Text(value.wrappedValue >= 1000 ? "1 km" : String(format: "%.0f m", value.wrappedValue))
                    .monospacedDigit()
                    .frame(width: 54, alignment: .trailing)
            }
        } label: { Text(title) }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ fmt: String) -> some View {
        LabeledContent {
            HStack {
                Slider(value: value, in: range)
                Text(String(format: fmt, value.wrappedValue))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 44, alignment: .trailing)
            }
        } label: { Text(title) }
    }
}

/// A small top-down truck with a wedge showing which way the 360° view is looking.
struct HeadingIndicator: View {
    let yaw: Float

    var body: some View {
        ZStack {
            Circle().fill(Color.haloNight.opacity(0.7))
            // View cone
            ConeShape(halfAngle: .degrees(30))
                .fill(Color.haloAmber.opacity(0.6))
                .rotationEffect(.degrees(Double(yaw)))
            TruckTopShape()
                .fill(.white, style: FillStyle(eoFill: true))
                .frame(width: 14, height: 28)
        }
        .frame(width: 64, height: 64)
        .help("Which way you're looking, relative to the truck")
    }
}

struct ConeShape: Shape {
    var halfAngle: Angle
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        p.move(to: c)
        p.addArc(center: c, radius: rect.width / 2, startAngle: .degrees(-90) - halfAngle,
                 endAngle: .degrees(-90) + halfAngle, clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// Simple top-down truck silhouette, front pointing up.
struct TruckTopShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(roundedRect: r, cornerRadius: r.width * 0.3)
        // Windshield and rear window cut-outs, drawn even-odd.
        p.addRoundedRect(in: CGRect(x: r.minX + r.width * 0.18, y: r.minY + r.height * 0.22,
                                    width: r.width * 0.64, height: r.height * 0.14),
                         cornerSize: CGSize(width: 2, height: 2))
        p.addRoundedRect(in: CGRect(x: r.minX + r.width * 0.2, y: r.minY + r.height * 0.52,
                                    width: r.width * 0.6, height: r.height * 0.06),
                         cornerSize: CGSize(width: 1, height: 1))
        return p
    }
}
