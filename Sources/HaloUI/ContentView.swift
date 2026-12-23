import HaloCore
import SwiftUI

enum ViewMode: String, CaseIterable, Identifiable {
    case clips = "Clips", map = "Map"
    var id: String { rawValue }
}

/// Sidebar filter. Gear Guard's three folders are shown together.
enum CategoryFilter: String, CaseIterable, Identifiable {
    case all = "All Recordings"
    case gearGuard = "Gear Guard"
    case saved = "Saved Clips"
    case incident = "Incident Cam"
    case drives = "Drives"
    case other = "Launch & Other"
    var id: String { rawValue }

    func matches(_ c: ClipCategory) -> Bool {
        switch self {
        case .all: return true
        case .gearGuard: return [.gearGuardEvent, .gearGuardIncident, .gearGuardStarred, .gearGuardOther].contains(c)
        case .saved: return c == .saved
        case .incident: return c == .incident
        case .drives: return c == .drive
        case .other: return [.launch, .export, .other].contains(c)
        }
    }
}

public struct ContentView: View {
    @EnvironmentObject private var library: LibraryStore
    @StateObject private var player = SyncedPlayer()
    @State private var selection: Recording.ID?
    @State private var mode: ViewMode = .clips
    @State private var filter: CategoryFilter = .all
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    #else
    private let compact = false
    #endif

    public init() {}

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("View", selection: $mode) {
                ForEach(ViewMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 160)
            .disabled(library.drive == nil)
        }
        ToolbarItem(placement: .primaryAction) {
            Button { library.chooseDrive() } label: { Label("Open Drive", systemImage: "externaldrive") }
                .help("Open a Rivian drive or a folder copied from it (⌘O)")
        }
    }

    private var filtered: [Recording] { library.recordings.filter { filter.matches($0.category) } }
    private var selected: Recording? { library.recordings.first { $0.id == selection } }

    public var body: some View {
        NavigationSplitView {
            Group {
                if compact && library.drive == nil {
                    WelcomeView()
                } else if compact && mode == .map {
                    // A phone shows one column, so the map takes the list's place.
                    LibraryMapView(recordings: filtered, selection: $selection) { mode = .clips }
                } else {
                    Sidebar(recordings: filtered, selection: $selection, filter: $filter)
                }
            }
            .navigationSplitViewColumnWidth(min: 270, ideal: 310, max: 420)
            .navigationTitle(library.drive == nil ? "Halo" : "Recordings")
            #if os(iOS)
            // On iOS, toolbar items must live on a screen inside the navigation.
            .toolbar { mainToolbar }
            #endif
        } detail: {
            Group {
                if library.drive == nil {
                    WelcomeView()
                } else if mode == .map && !compact {
                    LibraryMapView(recordings: filtered, selection: $selection) { mode = .clips }
                } else if let rec = selected {
                    PlayerScreen(recording: rec, metadata: library.metadata[rec.id])
                } else if library.isScanning {
                    ProgressView("Reading drive…")
                } else {
                    ContentUnavailableView("No clip selected", systemImage: "film.stack",
                                           description: Text("Choose a recording from the list, or switch to Map."))
                }
            }
        }
        .environmentObject(player)
        #if os(macOS)
        .toolbar { mainToolbar }
        #endif
        #if os(macOS)
        .navigationTitle(library.drive?.root.lastPathComponent ?? "Halo")
        #endif
        .fileImporter(isPresented: $library.isPickingDrive, allowedContentTypes: [.folder]) { result in
            library.handlePicked(result)
        }
        .onChange(of: selection) { _, newID in
            guard let rec = library.recordings.first(where: { $0.id == newID }) else {
                player.pause()   // e.g. back to the list on iPhone
                return
            }
            if mode == .map && compact { mode = .clips }
            if player.recordingID != rec.id { player.load(rec, metadata: library.metadata[rec.id]) }
        }
        .onChange(of: library.recordings) { _, recs in
            guard !recs.contains(where: { $0.id == selection }) else { return }
            // On a phone, opening a clip pushes a new screen, so don't open one by surprise
            // (launch with "-HaloOpenFirst YES" to do it anyway, e.g. for screenshots).
            let openFirst = !compact || UserDefaults.standard.bool(forKey: "HaloOpenFirst")
            selection = openFirst ? recs.first?.id : nil
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @EnvironmentObject private var library: LibraryStore
    let recordings: [Recording]
    @Binding var selection: Recording.ID?
    @Binding var filter: CategoryFilter

    private struct MonthSection: Identifiable {
        var id: Date
        var title: String
        var items: [Recording]
    }

    private var sections: [MonthSection] {
        let cal = FloatingTime.calendar
        let grouped = Dictionary(grouping: recordings) {
            cal.date(from: cal.dateComponents([.year, .month], from: $0.floatingStart)) ?? .distantPast
        }
        let fmt = FloatingTime.formatter("MMMM yyyy")
        return grouped.keys.sorted(by: >).map { key in
            MonthSection(id: key, title: fmt.string(from: key),
                         items: grouped[key]!.sorted { $0.floatingStart > $1.floatingStart })
        }
    }

    private var availableFilters: [CategoryFilter] {
        CategoryFilter.allCases.filter { f in f == .all || library.recordings.contains { f.matches($0.category) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DriveHeader()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            Picker("Show", selection: $filter) {
                ForEach(availableFilters) { f in
                    Text("\(f.rawValue) (\(library.recordings.filter { f.matches($0.category) }.count))").tag(f)
                }
            }
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .disabled(library.drive == nil)

            List(selection: $selection) {
                ForEach(sections) { section in
                    Section(section.title) {
                        ForEach(section.items) { rec in
                            RecordingRow(recording: rec, metadata: library.metadata[rec.id])
                                .tag(rec.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }
}

struct DriveHeader: View {
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        if let drive = library.drive {
            VStack(alignment: .leading, spacing: 3) {
                Label(drive.root.lastPathComponent, systemImage: "externaldrive.fill")
                    .font(.headline)
                    .lineLimit(1)
                Group {
                    if let d = drive.setupDate {
                        Text("Drive set up \(FloatingTime.formatter("MMM d, yyyy").string(from: d))")
                    }
                    if library.isScanning {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Reading clips…") }
                    } else {
                        let located = library.metadata.values.filter { $0.location != nil }.count
                        Text("\(library.recordings.count) recordings · \(located) with location")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let msg = library.errorMessage {
                    Text(msg).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            Text("No drive open").foregroundStyle(.secondary)
        }
    }
}

struct RecordingRow: View {
    let recording: Recording
    let metadata: RecordingMetadata?

    var body: some View {
        HStack(spacing: 12) {
            ThumbnailImage(kind: .frame, recording: recording, location: nil,
                           placeholderSymbol: recording.category.symbolName)
                .frame(width: 104, height: 69)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topLeading) {
                    Image(systemName: recording.category.symbolName)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(recording.category.color, in: Circle())
                        .padding(4)
                }
                .overlay(alignment: .bottomTrailing) {
                    if let d = metadata?.totalDuration, d > 0 {
                        Text(Format.duration(d))
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.65), in: Capsule())
                            .padding(4)
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(Format.time(recording.floatingStart))
                    .font(.headline)
                Text(Format.day(recording.floatingStart))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .lineLimit(1)

            Spacer(minLength: 4)

            if let loc = metadata?.location {
                ThumbnailImage(kind: .map, recording: recording, location: loc, placeholderSymbol: "map")
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
                    .help("Where this was recorded")
            }
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        let cams = recording.cameras
        let camText = cams.count == 1 ? cams[0].displayName + " cam" : "\(cams.count) cams"
        return recording.category.displayName + " · " + camText
    }
}

// MARK: - Welcome

struct WelcomeView: View {
    #if os(iOS)
    private let hint = "On iPhone or iPad, plug the drive into the USB-C port, tap Open Drive, and choose it under Locations."
    #else
    private let hint = ""
    #endif
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "externaldrive.badge.checkmark")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("Open your Rivian drive")
                .font(.title.bold())
            Text("Plug in the SSD from the center console, or choose a folder you copied from it.\nEverything stays on this device.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Open Drive…") { library.chooseDrive() }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            if !hint.isEmpty {
                Text(hint).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Helpers

extension ClipCategory {
    var color: Color {
        switch self {
        case .drive: return .blue
        case .saved: return .indigo
        case .gearGuardEvent, .gearGuardOther: return .orange
        case .gearGuardIncident: return .red
        case .gearGuardStarred: return .yellow
        case .incident: return .pink
        case .launch: return .purple
        case .export: return .teal
        case .other: return .gray
        }
    }
}

enum Format {
    static let dayTimeFmt = FloatingTime.formatter("EEE, MMM d · h:mm a")
    static let fullFmt = FloatingTime.formatter("EEEE, MMMM d, yyyy · h:mm a")
    static let clockFmt = FloatingTime.formatter("h:mm:ss a")

    static let timeFmt = FloatingTime.formatter("h:mm a")
    static let dayFmt = FloatingTime.formatter("EEE, MMM d")

    static func dayAndTime(_ d: Date) -> String { dayTimeFmt.string(from: d) }
    static func time(_ d: Date) -> String { timeFmt.string(from: d) }
    static func day(_ d: Date) -> String { dayFmt.string(from: d) }
    static func full(_ d: Date) -> String { fullFmt.string(from: d) }
    static func clock(_ d: Date) -> String { clockFmt.string(from: d) }

    static func duration(_ s: Double) -> String {
        let total = Int(s.rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    static func utcOffset(_ seconds: Int?) -> String? {
        guard let s = seconds else { return nil }
        let h = s / 3600, m = abs(s % 3600) / 60
        return m == 0 ? String(format: "UTC%+d", h) : String(format: "UTC%+d:%02d", h, m)
    }
}
