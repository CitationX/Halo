import HaloCore
import SwiftUI

// MARK: - Filter dropdown look

/// "Type: All ▾": reads as a dropdown (title, value, chevron, outlined capsule); stronger when a filter is on.
struct FilterChip: View {
    let icon: String
    let title: String
    let value: String
    var active = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(Color.haloAccent)
            Text(title).foregroundStyle(.secondary)
            Text(value).foregroundStyle(.primary).fontWeight(.semibold)
            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
        }
        .font(.footnote)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.haloAmber.opacity(active ? 0.28 : 0.1)))
        .overlay(Capsule().strokeBorder(Color.haloAmber.opacity(active ? 0.9 : 0.45), lineWidth: 1))
        .contentShape(Capsule())
    }
}

// MARK: - Date filter

/// Which recordings to show by date. Recording times are floating local clock times (stored as GMT),
/// so "now" and picked dates are converted the same way before comparing.
enum DateFilter: Hashable {
    case any, today, last7, last30
    case range(from: Date, to: Date)   // floating local dates, inclusive days

    var title: String {
        switch self {
        case .any: return "Any Date"
        case .today: return "Today"
        case .last7: return "Last 7 Days"
        case .last30: return "Last 30 Days"
        case .range(let a, let b):
            let f = FloatingTime.formatter("MMM d")
            return a == b ? f.string(from: a) : "\(f.string(from: a)) – \(f.string(from: b))"
        }
    }

    /// A real date (from Date() or a date picker) as the floating local time Halo uses.
    static func floating(_ d: Date) -> Date { d.addingTimeInterval(TimeInterval(TimeZone.current.secondsFromGMT(for: d))) }

    func matches(_ start: Date) -> Bool {
        let cal = FloatingTime.calendar
        let today = cal.startOfDay(for: Self.floating(Date()))
        switch self {
        case .any: return true
        case .today: return start >= today
        case .last7: return start >= cal.date(byAdding: .day, value: -6, to: today)!
        case .last30: return start >= cal.date(byAdding: .day, value: -29, to: today)!
        case .range(let a, let b):
            let from = cal.startOfDay(for: a), to = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: b))!
            return start >= from && start < to
        }
    }
}

struct DateFilterMenu: View {
    @Binding var filter: DateFilter
    /// Oldest and newest recording, to start the date pickers somewhere sensible.
    var span: ClosedRange<Date>?
    @State private var choosing = false
    @State private var from = Date()
    @State private var to = Date()

    var body: some View {
        Menu {
            Picker("Date", selection: $filter) {
                Text("Any Date").tag(DateFilter.any)
                Text("Today").tag(DateFilter.today)
                Text("Last 7 Days").tag(DateFilter.last7)
                Text("Last 30 Days").tag(DateFilter.last30)
            }
            Button("Choose Dates…") {
                if case .range(let a, let b) = filter {
                    from = a.addingTimeInterval(-TimeInterval(TimeZone.current.secondsFromGMT(for: a)))
                    to = b.addingTimeInterval(-TimeInterval(TimeZone.current.secondsFromGMT(for: b)))
                } else if let span {
                    // Pickers show real dates; recordings are floating, so convert back for the defaults.
                    to = span.upperBound.addingTimeInterval(-TimeInterval(TimeZone.current.secondsFromGMT()))
                    from = Calendar.current.date(byAdding: .day, value: -6, to: to) ?? to
                }
                choosing = true
            }
        } label: {
            FilterChip(icon: "calendar", title: "Date:", value: filter == .any ? "Any" : filter.title, active: filter != .any)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .sheet(isPresented: $choosing) {
            NavigationStack {
                Form {
                    DatePicker("From", selection: $from, displayedComponents: .date)
                    DatePicker("To", selection: $to, in: from..., displayedComponents: .date)
                }
                .navigationTitle("Choose Dates")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Show") {
                            filter = .range(from: DateFilter.floating(from), to: DateFilter.floating(max(from, to)))
                            choosing = false
                        }
                    }
                }
            }
            .presentationDetents([.medium])
            #if os(macOS)
            .frame(minWidth: 320, minHeight: 200)
            #endif
        }
        .accessibilityLabel("Filter by date: \(filter.title)")
    }
}

// MARK: - Which cameras a recording has

enum CameraText {
    static func short(_ c: CameraPosition) -> String {
        c == .gearGuard ? "Gear Guard" : c.displayName   // Front, Rear, Left, Right
    }

    /// "All 4" (with the camera icon), or "Front · Left" when only some are in the recording.
    static func list(_ cameras: [CameraPosition]) -> String {
        let order = CameraPosition.allCases.filter { cameras.contains($0) }
        let surround: Set<CameraPosition> = [.frontCenter, .rearCenter, .sideLeft, .sideRight]
        if surround.isSubset(of: Set(order)) {
            let extra = order.filter { !surround.contains($0) }.map(short)
            return (["All 4"] + extra).joined(separator: " + ")
        }
        return order.map(short).joined(separator: " · ")
    }
}

/// Which cameras a recording has, as words (readable on a selected row, unlike a diagram).
struct CameraSetText: View {
    let cameras: [CameraPosition]

    var body: some View {
        Label(CameraText.list(cameras), systemImage: "video")
            .labelStyle(.titleAndIcon)
            .accessibilityLabel("Cameras: " + cameras.map(\.displayName).joined(separator: ", "))
    }
}

/// Colored pill with the recording's type.
struct CategoryPill: View {
    let category: ClipCategory
    @Environment(\.colorScheme) private var scheme

    /// `c` moved toward white (1) or black (0) by `amount` (0…1).
    static func blend(_ c: Color, toward target: Float, by amount: Float) -> Color {
        let r = c.resolve(in: EnvironmentValues())
        let mix = { (v: Float) in Double(v + (target - v) * amount) }
        return Color(.sRGB, red: mix(r.red), green: mix(r.green), blue: mix(r.blue), opacity: Double(r.opacity))
    }

    var body: some View {
        Text(category.displayName)
            .font(.caption2.weight(.semibold))
            // Lighter in dark mode, deeper in light mode, so the text stands out from its tinted pill.
            .foregroundStyle(Self.blend(category.color, toward: scheme == .dark ? 1 : 0, by: scheme == .dark ? 0.45 : 0.25))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(category.color.opacity(0.15), in: Capsule())
    }
}

/// File size of a recording, worked out once in the background.
struct RecordingSizeText: View {
    let recording: Recording
    @State private var bytes: Int64?
    private static var cache: [String: Int64] = [:]

    var body: some View {
        Text(bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? " ")
            .task(id: recording.id) {
                if let hit = Self.cache[recording.id] { bytes = hit; return }
                let rec = recording
                let b = await Task.detached(priority: .utility) { LibraryStore.size(of: rec) }.value
                Self.cache[rec.id] = b
                bytes = b
            }
    }
}

/// Short address for a list row (city-level is enough there), looked up lazily and cached.
struct RowAddressText: View {
    let coordinate: Coordinate?
    @State private var text: String?

    var body: some View {
        Group {
            if let text {
                Label(text, systemImage: "mappin.and.ellipse").labelStyle(.titleAndIcon)
            } else if coordinate == nil {
                Label("No location", systemImage: "location.slash")
            } else {
                Text(" ")
            }
        }
        .task(id: coordinate) {
            guard let coordinate else { return }
            text = await AddressLookup.shared.address(for: coordinate)
        }
    }
}

/// The selected row: a light amber tint with an accent bar on the left, instead of a solid amber box.
struct SelectedRowBackground: View {
    let selected: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            if selected {
                Color.haloAmber.opacity(0.16)
                Rectangle().fill(Color.haloAmber).frame(width: 4)
            } else {
                Color.clear
            }
        }
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}
