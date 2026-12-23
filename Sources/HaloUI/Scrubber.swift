import SwiftUI

/// The playback position bar: drag or tap to move, with a marker at the moment that triggered the
/// recording. Tapping the marker jumps to just before it, so you see what led up to it.
struct Scrubber: View {
    /// Seconds into the recording where it was triggered, if known.
    let trigger: Double?
    @EnvironmentObject private var player: SyncedPlayer
    @State private var dragging = false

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

                // Trigger marker above the track
                if let trigger, player.duration > 0 {
                    let x = thumb / 2 + width * CGFloat(min(max(trigger / duration, 0), 1))
                    TriggerMarker()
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback position")
        .accessibilityValue(Format.duration(player.currentTime))
    }

    private func jumpToTrigger(_ trigger: Double) {
        player.seek(to: max(0, trigger - Self.leadIn))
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
