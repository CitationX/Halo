import AVFoundation
import HaloCore
import MapKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum CameraDisplayMode: String, CaseIterable, Identifiable {
    case layout = "Cameras", sphere = "360°"
    var id: String { rawValue }
}

/// True on iPhone in portrait (and narrow iPad split views). Always false on the Mac.
private struct IsCompactKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var isCompact: Bool {
        get { self[IsCompactKey.self] }
        set { self[IsCompactKey.self] = newValue }
    }
}

struct PlayerScreen: View {
    let recording: Recording
    let metadata: RecordingMetadata?
    @EnvironmentObject private var player: SyncedPlayer
    @State private var focused: CameraPosition?
    @AppStorage("cameraDisplayMode") private var displayMode: CameraDisplayMode = .layout
    /// Maximized: the map under the video is hidden so the video gets the room. Remembered.
    @AppStorage("player.maximized") private var maximized = false
    @State private var exporting = false
    @ObservedObject private var profiles = ProfileStore.shared
    /// Width of this screen, to switch to the stacked controls when the wide row wouldn't fit
    /// (iPad in portrait or split screen, a narrow Mac window).
    @State private var width: CGFloat = 2000
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact || width < 1100 }
    #else
    private var compact: Bool { width < 900 }
    #endif
    /// While fine-tuning on a narrow screen, the controls step aside for the 360° view.
    private var hideTransport: Bool { compact && profiles.isFineTuning && displayMode != .layout }

    /// 360° needs at least two of the four surround cameras.
    private var canShowSphere: Bool {
        player.cameras.filter { surroundCameras.contains($0) }.count >= 2
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, compact ? 12 : 16)
                .padding(.vertical, compact ? 6 : 10)
            Group {
                if displayMode != .layout && canShowSphere {
                    SphereScreen(location: metadata?.location)
                        .transition(.opacity)
                } else {
                    CarLayoutView(focused: $focused)
                        .transition(.opacity)
                }
            }
            // Cameras <-> 360°: a short crossfade instead of a hard cut.
            .animation(.easeInOut(duration: 0.25), value: displayMode)
            .padding(.horizontal, compact ? 4 : 10)
            .padding(.vertical, compact ? 4 : 0)
            .padding(.bottom, compact ? 0 : 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Stop at the safe area like the header and controls (a colour background would otherwise run
            // under the status-bar strip on the right of an unfolded iPhone Duo and look uneven).
            .background(Color.haloNight, ignoresSafeAreaEdges: [])
            Divider()
            if hideTransport {
                EmptyView()
            } else if compact {
                VStack(spacing: 10) {
                    TransportBar(recording: recording, metadata: metadata)
                    if !maximized, let meta = metadata, let loc = meta.location {
                        MiniMap(coordinate: loc, route: meta.route, title: recording.category.displayName)
                            .frame(height: 110)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(10)
            } else {
                HStack(alignment: .center, spacing: 16) {
                    TransportBar(recording: recording, metadata: metadata)
                    if !maximized, let meta = metadata, let loc = meta.location {
                        MiniMap(coordinate: loc, route: meta.route, title: recording.category.displayName)
                            .frame(width: 280, height: 130)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, maximized ? 8 : 12)
            }
        }
        .environment(\.isCompact, compact)
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { width = geo.size.width }
                .onChange(of: geo.size.width) { _, w in width = w }
        })
        .onChange(of: recording.id) { _, _ in focused = nil }
        // A people marker was tapped: in the Cameras view, enlarge the camera that saw them.
        .onReceive(CameraFocusRequest.shared.$serial.dropFirst()) { _ in
            guard displayMode == .layout || !canShowSphere,
                  let cam = CameraFocusRequest.shared.camera, player.cameras.contains(cam) else { return }
            withAnimation(.snappy(duration: 0.25)) { focused = cam }
        }
        // Smart review: look for people and animals in the clip that's open (cached after the first time).
        .task(id: recording.id) {
            guard UserDefaults.standard.object(forKey: "smartReview.auto") as? Bool ?? true,
                  PeopleScope.current.includes(recording.category) else { return }
            DetectionStore.shared.analyzeSoon(recording, durations: metadata?.segmentDurations ?? [])
        }
        .task {
            // Launch with "-HaloOpenExport YES" to open the export sheet (screenshots, testing).
            if UserDefaults.standard.bool(forKey: "HaloOpenExport") {
                try? await Task.sleep(for: .seconds(1))
                exporting = true
            }
        }
        #if os(iOS)
        .navigationTitle(Format.dayAndTime(recording.floatingStart))
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder
    private var header: some View {
        if compact {
            HStack(spacing: 8) {
                // Icon only: the view picker needs the room on a phone. The name is in the help/VoiceOver.
                Image(systemName: recording.category.symbolName)
                    .font(.subheadline)
                    .foregroundStyle(recording.category.color)
                    .help(recording.category.displayName)
                    .accessibilityLabel(recording.category.displayName)
                // Where it was recorded: here rather than over the video, where it covered cameras.
                RowAddressText(coordinate: metadata?.location)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if player.isLoading { ProgressView().controlSize(.small) }
                modePicker.frame(width: 210)
                exportButton
                maximizeButton
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: recording.category.symbolName)
                    .foregroundStyle(recording.category.color)
                Text(Format.full(recording.floatingStart))
                    .font(.title3.weight(.semibold))
                Text(recording.category.displayName)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let tz = Format.utcOffset(metadata?.utcOffsetSeconds) {
                    Text(tz).font(.caption).foregroundStyle(.tertiary)
                }
                RowAddressText(coordinate: metadata?.location)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if player.isLoading { ProgressView().controlSize(.small) }
                modePicker.frame(width: 210)
                exportButton
                maximizeButton
                #if os(macOS)
                Button {
                    let urls = recording.segments.flatMap { $0.files.values }
                    NSWorkspace.shared.activateFileViewerSelecting(urls)
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .buttonStyle(.borderless)
                #endif
            }
        }
    }

    private var exportButton: some View {
        Button {
            exporting = true
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.body.weight(.semibold))
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .keyboardShortcut("e", modifiers: .command)
        .help("Export or share this recording (⌘E)")
        .accessibilityLabel("Export or share")
        .sheet(isPresented: $exporting) {
            ExportSheet(recording: recording, metadata: metadata, playhead: player.currentTime)
        }
    }

    private var maximizeButton: some View {
        Button {
            withAnimation(.snappy(duration: 0.3)) { maximized.toggle() }
        } label: {
            Image(systemName: maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.body.weight(.semibold))
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .keyboardShortcut("m", modifiers: [])
        .help(maximized ? "Show the map again (M)" : "Bigger video: hide the map (M)")
        .accessibilityLabel(maximized ? "Show map" : "Maximize video")
    }

    private var modePicker: some View {
        Picker("View", selection: $displayMode) {
            ForEach(CameraDisplayMode.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(!canShowSphere)
        .help(canShowSphere ? "Switch between the camera layout and the 360° view" : "This recording has only one camera")
    }
}

// MARK: - Camera layout

let surroundCameras: Set<CameraPosition> = [.frontCenter, .rearCenter, .sideLeft, .sideRight]

/// Cameras placed where they are on the vehicle: front on top, rear below, left and right on their sides.
/// Tap a camera to make it big; tap it again to go back.
struct CarLayoutView: View {
    @EnvironmentObject private var player: SyncedPlayer
    @Binding var focused: CameraPosition?

    private let aspect: CGFloat = 1920.0 / 1536.0
    private let gap: CGFloat = 6
    private let truckGap: CGFloat = 46

    var body: some View {
        let cams = player.cameras
        GeometryReader { geo in
            let W = geo.size.width, H = geo.size.height
            if let f = focused, cams.contains(f), cams.count > 1 {
                focusedLayout(f, cams: cams, size: geo.size)
            } else if cams.count >= 2 {
                if H > W * 0.9 {
                    tallLayout(cams, W: W, H: H)
                } else {
                    wideLayout(cams, W: W, H: H)
                }
            } else if let only = cams.first {
                tile(only)
            }
        }
    }

    /// Landscape: left | front over rear | right.
    private func wideLayout(_ cams: [CameraPosition], W: CGFloat, H: CGFloat) -> some View {
        let tw = max(10, min((W - 2 * gap) / 3, (H - truckGap) / 2 * aspect))
        let th = tw / aspect
        let cx = W / 2, cy = H / 2
        return ZStack {
            slot(.frontCenter, cams, at: CGPoint(x: cx, y: cy - truckGap / 2 - th / 2), size: CGSize(width: tw, height: th))
            slot(.rearCenter, cams, at: CGPoint(x: cx, y: cy + truckGap / 2 + th / 2), size: CGSize(width: tw, height: th))
            slot(.sideLeft, cams, at: CGPoint(x: cx - tw - gap, y: cy), size: CGSize(width: tw, height: th))
            slot(.sideRight, cams, at: CGPoint(x: cx + tw + gap, y: cy), size: CGSize(width: tw, height: th))
            slot(.gearGuard, cams, at: CGPoint(x: cx - tw - gap, y: cy - truckGap / 2 - th / 2 - th / 4),
                 size: CGSize(width: tw * 0.7, height: th * 0.7))
            truck.position(x: cx, y: cy)
        }
        .frame(width: W, height: H)
    }

    /// Portrait phone: front on top, left and right side by side with the truck between, rear at the bottom.
    private func tallLayout(_ cams: [CameraPosition], W: CGFloat, H: CGFloat) -> some View {
        let sideW = max(10, min((W - truckGap * 0.6 - 2 * gap) / 2, (H - 2 * gap) / 3 * aspect))
        let sideH = sideW / aspect
        let mainW = min(W, (H - sideH - 2 * gap) / 2 * aspect)
        let mainH = mainW / aspect
        let total = mainH * 2 + sideH + 2 * gap
        let top = (H - total) / 2
        let cx = W / 2
        let midY = top + mainH + gap + sideH / 2
        return ZStack {
            slot(.frontCenter, cams, at: CGPoint(x: cx, y: top + mainH / 2), size: CGSize(width: mainW, height: mainH))
            slot(.sideLeft, cams, at: CGPoint(x: cx - sideW / 2 - truckGap * 0.3 - gap / 2, y: midY), size: CGSize(width: sideW, height: sideH))
            slot(.sideRight, cams, at: CGPoint(x: cx + sideW / 2 + truckGap * 0.3 + gap / 2, y: midY), size: CGSize(width: sideW, height: sideH))
            slot(.rearCenter, cams, at: CGPoint(x: cx, y: top + mainH + sideH + 2 * gap + mainH / 2), size: CGSize(width: mainW, height: mainH))
            truck.scaleEffect(0.8).position(x: cx, y: midY)
        }
        .frame(width: W, height: H)
    }

    private var truck: some View {
        TruckTopShape()
            .fill(.white.opacity(0.85), style: FillStyle(eoFill: true))
            .frame(width: 18, height: 36)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func slot(_ cam: CameraPosition, _ cams: [CameraPosition], at p: CGPoint, size: CGSize) -> some View {
        if cams.contains(cam) {
            tile(cam)
                .frame(width: size.width, height: size.height)
                .position(p)
        }
    }

    @ViewBuilder
    private func focusedLayout(_ f: CameraPosition, cams: [CameraPosition], size: CGSize) -> some View {
        let others = cams.filter { $0 != f }
        if size.height > size.width {
            VStack(spacing: gap) {
                tile(f)
                HStack(spacing: gap) { ForEach(others, id: \.self) { tile($0) } }
                    .frame(height: size.width / CGFloat(max(others.count, 1)) / aspect)
            }
        } else {
            VStack(spacing: gap) {
                tile(f)
                HStack(spacing: gap) { ForEach(others, id: \.self) { tile($0) } }
                    .frame(height: size.height * 0.22)
            }
        }
    }

    private func tile(_ cam: CameraPosition) -> some View {
        VideoTile(player: player.players[cam], label: cam.displayName, isFocused: focused == cam)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.25)) { focused = (focused == cam) ? nil : cam }
            }
            .help(focused == cam ? "Click to show all cameras" : "Click to enlarge")
    }
}

struct VideoTile: View {
    let player: AVPlayer?
    let label: String
    let isFocused: Bool

    var body: some View {
        PlayerLayerView(player: player)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .overlay(alignment: .topLeading) {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(5)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Video layer

/// AVPlayerLayer as the view's own layer. No built-in controls: all cameras share one transport bar.
#if os(macOS)
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer?
    func makeNSView(context: Context) -> PlayerLayerHostView { PlayerLayerHostView() }
    func updateNSView(_ view: PlayerLayerHostView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class PlayerLayerHostView: NSView {
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
}
#else
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer?
    func makeUIView(context: Context) -> PlayerLayerHostView { PlayerLayerHostView() }
    func updateUIView(_ view: PlayerLayerHostView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class PlayerLayerHostView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}
#endif

// MARK: - Transport

struct TransportBar: View {
    let recording: Recording
    let metadata: RecordingMetadata?
    @EnvironmentObject private var player: SyncedPlayer
    @Environment(\.isCompact) private var compact

    var body: some View {
        VStack(spacing: compact ? 6 : 8) {
            Scrubber(trigger: metadata?.triggerTime, recordingID: recording.id)

            if compact {
                HStack {
                    Text(Format.clock(recording.floatingStart.addingTimeInterval(player.currentTime)))
                        .font(.system(.subheadline, design: .monospaced).weight(.medium))
                    Spacer()
                    Text("\(Format.duration(player.currentTime)) / \(Format.duration(player.duration))")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                ZStack {
                    controls
                    HStack { speedMenu; Spacer() }
                }
            } else {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Format.clock(recording.floatingStart.addingTimeInterval(player.currentTime)))
                            .font(.system(.title3, design: .monospaced).weight(.medium))
                        Text("Time recorded by the car")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(minWidth: 150, alignment: .leading)
                    Spacer()
                    controls
                    Spacer()
                    if let trigger = metadata?.triggerTime {
                        Button {
                            player.seek(to: max(0, trigger - Scrubber.leadIn))
                            if !player.isPlaying { player.play() }
                        } label: {
                            Label("Trigger", systemImage: "bolt.fill")
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .buttonStyle(.bordered).tint(.haloAmber).foregroundStyle(Color.haloAccent)
                        .keyboardShortcut("t", modifiers: [])
                        .help("Jump to \(Int(Scrubber.leadIn)) s before the moment that triggered this recording (T)")
                    }
                    speedMenu
                    Text("\(Format.duration(player.currentTime)) / \(Format.duration(player.duration))")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 110, alignment: .trailing)
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: compact ? 16 : 14) {
            Button { player.skip(seconds: -5) } label: { Image(systemName: "gobackward.5") }
                .keyboardShortcut(.leftArrow, modifiers: .shift)
                .help("Back 5 seconds (⇧←)")
            Button { player.step(frames: -1) } label: { Image(systemName: "backward.frame.fill") }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .help("Previous frame (←)")
            Button { player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Color.haloNight)
                    .frame(width: 44, height: 44)
                    .background(Color.haloAmber, in: Circle())
                    .contentShape(Circle())
            }
            .keyboardShortcut(.space, modifiers: [])
            .help("Play / Pause (Space)")
            Button { player.step(frames: 1) } label: { Image(systemName: "forward.frame.fill") }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .help("Next frame (→)")
            Button { player.skip(seconds: 5) } label: { Image(systemName: "goforward.5") }
                .keyboardShortcut(.rightArrow, modifiers: .shift)
                .help("Forward 5 seconds (⇧→)")
        }
        .buttonStyle(.borderless)
        .font(.title3)
        .disabled(player.players.isEmpty)
    }

    private var speedMenu: some View {
        Menu {
            Picker("Speed", selection: $player.rate) {
                ForEach(SyncedPlayer.rates, id: \.self) { r in
                    Text(Self.rateLabel(r)).tag(r)
                }
            }
        } label: {
            Text(Self.rateLabel(player.rate))
                .font(.callout.monospacedDigit())
                .frame(minWidth: 44)
        }
        .fixedSize()
        .help("Playback speed")
    }

    static func rateLabel(_ r: Float) -> String { r == r.rounded() ? "\(Int(r))×" : "\(r.formatted())×" }
}

// MARK: - Mini map

struct MiniMap: View {
    let coordinate: Coordinate
    let route: [Coordinate]
    let title: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        Map(initialPosition: route.count > 1 ? .automatic : .region(MKCoordinateRegion(
            center: coordinate.clLocation, latitudinalMeters: 900, longitudinalMeters: 900))) {
            if route.count > 1 {
                MapPolyline(coordinates: route.map(\.clLocation)).stroke(Color.haloAmber, lineWidth: 4)
            }
            Marker(title, coordinate: coordinate.clLocation)
                .tint(Color.haloAmber)
        }
        .id(coordinate)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .bottomTrailing) {
            Button {
                openURL(URL(string: "https://maps.apple.com/?ll=\(coordinate.latitude),\(coordinate.longitude)&q=Clip%20location")!)
            } label: {
                Label("Open in Maps", systemImage: "arrow.up.forward.app")
                    .font(.caption)
            }
            .buttonStyle(.borderedProminent).tint(.haloAmber)
            .controlSize(.mini)
            .padding(6)
        }
    }
}

extension Coordinate {
    var clLocation: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}
