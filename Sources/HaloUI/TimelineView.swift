import HaloCore
import SwiftUI

/// Browse recordings by day: pick a day, see its recordings on a time strip, tap one to play it.
struct TimelineView: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var detections = DetectionStore.shared
    let recordings: [Recording]
    @Binding var selection: Recording.ID?
    var onPlay: () -> Void

    @State private var day: Date?

    private var calendar: Calendar { FloatingTime.calendar }

    /// Days that have recordings, newest first, with their recordings.
    private var days: [(day: Date, items: [Recording])] {
        let grouped = Dictionary(grouping: recordings) { calendar.startOfDay(for: $0.floatingStart) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!.sorted { $0.floatingStart < $1.floatingStart }) }
    }

    var body: some View {
        let days = self.days
        let current = day.flatMap { d in days.first { $0.day == d } } ?? days.first
        VStack(alignment: .leading, spacing: 0) {
            dayPicker(days, current: current?.day)
            Divider()
            if let current {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(FloatingTime.formatter("EEEE, MMMM d, yyyy").string(from: current.day))
                            .font(.title3.weight(.semibold))
                        DayStrip(items: current.items, metadata: library.metadata, results: detections.results,
                                 selection: selection) { play($0) }
                            .frame(height: 96)
                        Text("\(current.items.count) recording\(current.items.count == 1 ? "" : "s")")
                            .font(.caption).foregroundStyle(.secondary)
                        LazyVStack(spacing: 8) {
                            ForEach(current.items) { rec in
                                Button { play(rec) } label: {
                                    RecordingRow(recording: rec, metadata: library.metadata[rec.id])
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(16)
                }
            } else {
                ContentUnavailableView("No recordings", systemImage: "calendar",
                                       description: Text("Open a drive to see its recordings by day."))
            }
        }
    }

    private func play(_ rec: Recording) {
        selection = rec.id
        onPlay()
    }

    private func dayPicker(_ days: [(day: Date, items: [Recording])], current: Date?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(days, id: \.day) { entry in
                    let on = entry.day == current
                    Button { day = entry.day } label: {
                        VStack(spacing: 2) {
                            Text(FloatingTime.formatter("EEE").string(from: entry.day).uppercased())
                                .font(.caption2.weight(.semibold))
                            Text(FloatingTime.formatter("d").string(from: entry.day))
                                .font(.title3.weight(.bold))
                            Text(FloatingTime.formatter("MMM").string(from: entry.day))
                                .font(.caption2)
                            HStack(spacing: 2) {
                                ForEach(Array(Set(entry.items.map(\.category.color))).prefix(3).indices, id: \.self) { i in
                                    Circle().fill(Array(Set(entry.items.map(\.category.color)))[i]).frame(width: 5, height: 5)
                                }
                            }
                            .frame(height: 6)
                        }
                        .frame(width: 52, height: 76)
                        .foregroundStyle(on ? Color.haloNight : .primary)
                        .background(on ? Color.haloAmber : Color.secondary.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(FloatingTime.formatter("EEEE MMMM d").string(from: entry.day)), \(entry.items.count) recordings")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }
}

/// One day's recordings on a time strip, zoomed to the part of the day that has activity.
private struct DayStrip: View {
    let items: [Recording]
    let metadata: [Recording.ID: RecordingMetadata]
    let results: [Recording.ID: DetectionResult]
    let selection: Recording.ID?
    var onTap: (Recording) -> Void

    private var calendar: Calendar { FloatingTime.calendar }

    var body: some View {
        GeometryReader { geo in
            let (from, to) = window()
            let span = max(to - from, 1)
            let W = geo.size.width
            let lanes = laneAssignments()
            ZStack(alignment: .topLeading) {
                // Hour ticks
                ForEach(hourTicks(from: from, to: to), id: \.self) { s in
                    let x = W * CGFloat((s - from) / span)
                    Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 1, height: geo.size.height - 18)
                        .position(x: x, y: (geo.size.height - 18) / 2)
                    Text(hourLabel(s)).font(.caption2).foregroundStyle(.secondary)
                        .position(x: x, y: geo.size.height - 7)
                }
                // Recordings
                ForEach(items) { rec in
                    let start = secondsIntoDay(rec.floatingStart)
                    let dur = metadata[rec.id]?.totalDuration ?? 60
                    let x = W * CGFloat((start - from) / span)
                    let w = max(26, W * CGFloat(dur / span))
                    let lane = lanes[rec.id] ?? 0
                    let laneH: CGFloat = 32
                    Button { onTap(rec) } label: {
                        HStack(spacing: 3) {
                            Image(systemName: rec.category.symbolName)
                            if metadata[rec.id]?.triggerTime != nil { Image(systemName: "bolt.fill") }
                            if results[rec.id]?.hasPeople == true { Image(systemName: "figure.walk") }
                        }
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .frame(width: w, height: laneH - 4)
                        .background(rec.category.color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(selection == rec.id ? Color.haloAmber : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .position(x: x + w / 2, y: 4 + laneH * CGFloat(lane) + laneH / 2)
                    .help("\(rec.category.displayName) · \(Format.time(rec.floatingStart))")
                    .accessibilityLabel("\(rec.category.displayName) at \(Format.time(rec.floatingStart))")
                }
            }
        }
    }

    private func secondsIntoDay(_ d: Date) -> Double { d.timeIntervalSince(calendar.startOfDay(for: d)) }

    /// From half an hour before the first recording to half an hour after the last (at least 2 h).
    private func window() -> (Double, Double) {
        let starts = items.map { secondsIntoDay($0.floatingStart) }
        let ends = items.map { secondsIntoDay($0.floatingStart) + (metadata[$0.id]?.totalDuration ?? 60) }
        var from = (starts.min() ?? 0) - 1800
        var to = (ends.max() ?? 86400) + 1800
        if to - from < 7200 { let mid = (from + to) / 2; from = mid - 3600; to = mid + 3600 }
        return (max(0, from), min(86400, to))
    }

    private func hourTicks(from: Double, to: Double) -> [Double] {
        let span = to - from
        let step: Double = span > 12 * 3600 ? 3 * 3600 : span > 5 * 3600 ? 3600 : 1800
        var t = (from / step).rounded(.up) * step
        var out: [Double] = []
        while t <= to { out.append(t); t += step }
        return out
    }

    private func hourLabel(_ s: Double) -> String {
        let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
        let h12 = h % 12 == 0 ? 12 : h % 12
        return m == 0 ? "\(h12)\(h < 12 ? "a" : "p")" : "\(h12):\(String(format: "%02d", m))"
    }

    /// Recordings that overlap in time go on separate rows.
    private func laneAssignments() -> [Recording.ID: Int] {
        var laneEnds: [Double] = []
        var out: [Recording.ID: Int] = [:]
        for rec in items {
            let start = secondsIntoDay(rec.floatingStart)
            let end = start + max(metadata[rec.id]?.totalDuration ?? 60, 300)   // leave room for the label
            if let i = laneEnds.firstIndex(where: { $0 <= start }) {
                out[rec.id] = i
                laneEnds[i] = end
            } else {
                out[rec.id] = min(laneEnds.count, 1)
                if laneEnds.count < 2 { laneEnds.append(end) } else { laneEnds[1] = max(laneEnds[1], end) }
            }
        }
        return out
    }
}
