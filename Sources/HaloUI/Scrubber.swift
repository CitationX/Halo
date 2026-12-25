import HaloCore
import SwiftUI

/// The playback position bar: drag or tap to move, with a marker at the moment that triggered the
/// recording. Tapping the marker jumps to just before it, so you see what led up to it.
struct Scrubber: View {
    /// Seconds into the recording where it was triggered, if known.
    let trigger: Double?
    /// The recording shown, for its smart-review moments (people, animals).
    var recordingID: String? = nil
    @EnvironmentObject private var player: SyncedPlayer
    @ObservedObject private var detections = DetectionStore.shared
    @State private var dragging = false
    /// The trigger marker grows briefly when a clip opens, so it's easy to spot.
    @State private var pulse = false
    /// Bumped on every jump (trigger or a people marker), for a light tap on iPhone.
    @State private var jumps = 0

    /// How far before the trigger the marker jumps to.
    static let leadIn: Double = 2

    private let thumb: CGFloat = 16
    private let track: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width - thumb
            let duration = max(player.duration, 0.001)
            let progress = CGFloat(min(max(player.currentTime / duration, 0), 1))
            let midY = geo.size.height - thumb / 2 - 2

            ZStack(alignment: .topLeading) {
                // Track and played part
                Capsule()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(width: width, height: track)
                    .position(x: thumb / 2 + width / 2, y: midY)
                Capsule()
                    .fill(Color.haloAmber)
                    .frame(width: max(track, width * progress), height: track)
                    .position(x: thumb / 2 + width * progress / 2, y: midY)

                // People / animals Halo found, as small markers above the track
                if player.duration > 0, let id = recordingID, let result = detections.results[id] {
                    ForEach(Array(result.moments.enumerated()), id: \.offset) { _, moment in
                        let x = thumb / 2 + width * CGFloat(min(max(moment.time / duration, 0), 1))
                        MomentMarker(kind: moment.kind, camera: moment.camera)
                            .position(x: x, y: midY - 12)
                            .highPriorityGesture(TapGesture().onEnded {
                                jump(to: moment.time - 1)
                                if let cam = moment.camera { CameraFocusRequest.shared.show(cam) }
                            })
                            .help((moment.kind == .person ? "Person seen here" : "Animal seen here")
                                  + (moment.camera.map { " by the \($0.displayName.lowercased()) camera" } ?? ""))
                            .accessibilityLabel((moment.kind == .person ? "Person at \(Format.duration(moment.time))" : "Animal at \(Format.duration(moment.time))")
                                                + (moment.camera.map { ", \($0.displayName) camera" } ?? ""))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { jump(to: moment.time - 1) }
                    }
                }

                // Trigger marker above the track
                if let trigger, player.duration > 0 {
                    let x = thumb / 2 + width * CGFloat(min(max(trigger / duration, 0), 1))
                    TriggerMarker()
                        .scaleEffect(pulse ? 1.35 : 1, anchor: .bottom)
                        .position(x: x, y: midY - 14)
                        .highPriorityGesture(TapGesture().onEnded { jumpToTrigger(trigger) })
                        .help("Triggered here · click to jump to \(Int(Self.leadIn)) s before")
                        .accessibilityLabel("Trigger point")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { jumpToTrigger(trigger) }
                    // Faint tick through the track so the spot reads at a glance
                    Rectangle()
                        .fill(Color.haloAmber.opacity(0.9))
                        .frame(width: 2, height: track + 6)
                        .position(x: x, y: midY)
                        .allowsHitTesting(false)
                }

                // Thumb
                Circle()
                    .fill(.white)
                    .overlay(Circle().strokeBorder(Color.haloAmber, lineWidth: 3))
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: dragging ? thumb + 4 : thumb, height: dragging ? thumb + 4 : thumb)
                    .position(x: thumb / 2 + width * progress, y: midY)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle().inset(by: -4))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if !dragging {
                            dragging = true
                            player.beginScrub()
                        }
                        let fraction = min(max((g.location.x - thumb / 2) / max(width, 1), 0), 1)
                        player.scrub(to: Double(fraction) * duration)
                    }
                    .onEnded { _ in
                        dragging = false
                        player.endScrub()
                    }
            )
        }
        .frame(height: 38)
        .animation(.easeOut(duration: 0.12), value: dragging)
        .sensoryFeedback(.impact(weight: .light), trigger: jumps)
        .task(id: recordingID) {
            // Once per clip: a short pulse of the trigger marker.
            guard trigger != nil else { return }
            try? await Task.sleep(for: .milliseconds(500))
            withAnimation(.spring(duration: 0.3, bounce: 0.5)) { pulse = true }
            try? await Task.sleep(for: .milliseconds(320))
            withAnimation(.easeOut(duration: 0.3)) { pulse = false }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback position")
        .accessibilityValue(Format.duration(player.currentTime))
    }

    private func jumpToTrigger(_ trigger: Double) { jump(to: trigger - Self.leadIn) }

    /// Markers: jump to just before the moment and play from there.
    private func jump(to seconds: Double) {
        jumps += 1
        player.seek(to: max(0, seconds))
        if !player.isPlaying { player.play() }
    }
}

/// A small amber flag pointing down at the trigger moment.
private struct TriggerMarker: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.haloNight)
                .frame(width: 18, height: 16)
                .background(Color.haloAmber, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Triangle()
                .fill(Color.haloAmber)
                .frame(width: 8, height: 4)
        }
        .frame(width: 30, height: 30)      // bigger hit area than the drawing
        .contentShape(Rectangle())
    }
}

/// A small round marker for a person or animal Halo found.
private struct MomentMarker: View {
    let kind: Detection.Kind
    /// Which camera saw it, as a small arrow: up front, right, down rear, left.
    var camera: CameraPosition?

    private var arrow: String? {
        switch camera {
        case .frontCenter: return "arrow.up"
        case .rearCenter: return "arrow.down"
        case .sideLeft: return "arrow.left"
        case .sideRight: return "arrow.right"
        case .gearGuard: return "car.fill"
        case nil: return nil
        }
    }

    var body: some View {
        Image(systemName: kind == .person ? "figure.walk" : "pawprint.fill")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 15, height: 15)
            .background(Color.haloGlacier, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1))
            .overlay(alignment: .bottomTrailing) {
                if let arrow {
                    Image(systemName: arrow)
                        .font(.system(size: 6, weight: .heavy))
                        .foregroundStyle(Color.haloNight)
                        .frame(width: 10, height: 10)
                        .background(Color.haloAmber, in: Circle())
                        .offset(x: 5, y: 4)
                }
            }
            .frame(width: 26, height: 26)      // bigger hit area than the drawing
            .contentShape(Rectangle())
    }
}

private struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}
