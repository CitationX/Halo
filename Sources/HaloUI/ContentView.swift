import HaloCore
import SwiftUI

enum ViewMode: String, CaseIterable, Identifiable {
    case clips = "Clips", timeline = "Days", map = "Map"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .clips: return "list.bullet.rectangle"
        case .timeline: return "calendar"
        case .map: return "map"
        }
    }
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
    @State private var dateFilter: DateFilter = .any
    @State private var peopleOnly = false
    @AppStorage("player.autoplayNext") private var autoplayNext = false
    /// The next selection came from "play next", so it should start playing.
    @State private var playNextPending = false
    /// Foldable iPhone partly folded like a book: list on one half, video on the other, split at the crease.
    @State private var partlyFolded = false
    @State private var windowWidth: CGFloat = 0
    private var bookLayout: Bool { partlyFolded && !compact && windowWidth > 0 }
    @ObservedObject private var detections = DetectionStore.shared
    @State private var showSettings = false
    /// Result of opening a .halocal from Finder, Files, AirDrop or Messages.
    @State private var openedCalibration: String?
    /// Maximized (from the player) also hides the sidebar on iPad and Mac, so the video gets the screen.
    @AppStorage("player.maximized") private var maximized = false
    @State private var columns: NavigationSplitViewVisibility = .automatic
    /// On a phone (one column), which column shows: the list, or the video once a clip is picked.
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    #else
    private let compact = false
    #endif

    public init() {
        // Keep the preview cache in check (cheap; only removes old thumbnails above 500 MB).
        DispatchQueue.global(qos: .background).async { CacheManager.trim() }
    }

    /// iPad: the view switch goes in the sidebar (its top bar also holds the system's sidebar button).
    private var pickerInSidebar: Bool {
        #if os(iOS)
        return !compact
        #else
        return false
        #endif
    }

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        if !pickerInSidebar {
        ToolbarItem(placement: .principal) {
            Picker("View", selection: $mode) {
                ForEach(ViewMode.allCases) { m in
                    #if os(iOS)
                    // Icons fit the narrow iPad sidebar; VoiceOver still reads the names.
                    Label(m.rawValue, systemImage: m.symbol).labelStyle(.iconOnly).tag(m)
                    #else
                    Text(m.rawValue).tag(m)
                    #endif
                }
            }
            .pickerStyle(.segmented)
            #if os(iOS)
            .frame(width: 150)
            #else
            .frame(width: 220)
            #endif
            .disabled(library.drive == nil)
        }
        }
        #if os(iOS)
        // Both on the right: on iPad the top left belongs to the system's sidebar button,
        // and a button of ours there sat on top of it.
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
            Button { library.chooseDrive() } label: { Label("Open Drive", systemImage: "externaldrive") }
        }
        #else
        ToolbarItem(placement: .primaryAction) {
            Button { library.chooseDrive() } label: { Label("Open Drive", systemImage: "externaldrive") }
                .help("Open a Rivian drive or a folder copied from it (⌘O)")
        }
        #endif
    }

    private var filtered: [Recording] {
        library.recordings.filter {
            filter.matches($0.category) && dateFilter.matches($0.floatingStart)
                && (!peopleOnly || detections.results[$0.id]?.hasPeople == true)
        }
    }
    private var selected: Recording? { library.recordings.first { $0.id == selection } }

    public var body: some View {
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $compactColumn) {
            Group {
                if compact && library.drive == nil {
                    WelcomeView()
                } else if compact && mode == .map {
                    // A phone shows one column, so the map takes the list's place.
                    LibraryMapView(recordings: filtered, selection: $selection) { mode = .clips }
                } else if compact && mode == .timeline {
                    TimelineView(recordings: filtered, selection: $selection) { mode = .clips }
                } else {
                    Sidebar(recordings: filtered, selection: $selection, filter: $filter, dateFilter: $dateFilter, peopleOnly: $peopleOnly,
                            mode: pickerInSidebar ? $mode : nil, systemSelection: compact)
                }
            }
            .navigationSplitViewColumnWidth(min: bookLayout ? windowWidth / 2 : 270,
                                            ideal: bookLayout ? windowWidth / 2 : 310,
                                            max: bookLayout ? windowWidth / 2 : 420)
            .navigationTitle(library.drive == nil ? "" : "Recordings")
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
                } else if mode == .timeline && !compact {
                    TimelineView(recordings: filtered, selection: $selection) { mode = .clips }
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
        // Side by side, so selecting a clip doesn't slide the list away (iPad portrait).
        .navigationSplitViewStyle(.balanced)
        .environmentObject(player)
        .background {
            GeometryReader { g in
                Color.clear
                    .onAppear { windowWidth = g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing }
                    .onChange(of: g.size.width) { _, w in windowWidth = w + g.safeAreaInsets.leading + g.safeAreaInsets.trailing }
            }
            #if os(iOS)
            HingeMonitor(partlyFolded: $partlyFolded).frame(width: 0, height: 0)
            #endif
        }
        .onChange(of: partlyFolded) { _, folded in
            guard !compact else { return }
            withAnimation(.snappy(duration: 0.3)) { columns = folded ? .all : (maximized ? .detailOnly : .automatic) }
        }
        #if os(macOS)
        .toolbar { mainToolbar }
        #endif
        #if os(macOS)
        .navigationTitle(library.drive?.displayName ?? "Halo")
        #endif
        .tint(.haloAccent)
        // A .halocal (or calibration .json) opened from outside Halo: add it as a profile and use it.
        .onOpenURL { url in
            guard ["halocal", "json"].contains(url.pathExtension.lowercased()) else { return }
            openedCalibration = ProfileStore.shared.importFile(url)
        }
        .alert("Calibration", isPresented: Binding(get: { openedCalibration != nil }, set: { if !$0 { openedCalibration = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text((openedCalibration ?? "") + " Switch to the 360° view to see it; Adjust lists your profiles.")
        }
        .fileImporter(isPresented: $library.isPickingDrive, allowedContentTypes: [.folder]) { result in
            library.handlePicked(result)
        }
        .onChange(of: compactColumn) { _, column in
            // Back to the list on a phone: clear the pick, so tapping the same clip opens it again.
            if compact && column == .sidebar { selection = nil }
        }
        .onChange(of: selection) { _, newID in
            guard let rec = library.recordings.first(where: { $0.id == newID }) else {
                player.pause()   // e.g. back to the list on iPhone
                return
            }
            if compact { compactColumn = .detail }
            if mode != .clips && compact { mode = .clips }
            if player.recordingID != rec.id {
                player.load(rec, metadata: library.metadata[rec.id], autoplay: playNextPending ? true : nil)
            }
            playNextPending = false
        }
        .onChange(of: player.finishedCount) { _, _ in
            // Play next: the clip below in the list (the next older one), within the current filters.
            guard autoplayNext, let current = selection else { return }
            let ordered = filtered.sorted { $0.floatingStart > $1.floatingStart }
            guard let i = ordered.firstIndex(where: { $0.id == current }), i + 1 < ordered.count else { return }
            playNextPending = true
            selection = ordered[i + 1].id
        }
        .onChange(of: library.drive?.root) { _, root in
            DetectionStore.shared.reset()
            if root == nil { player.unload() }   // closed or ejected: let go of the files
            // A drive (or the sample) just opened: keep the list showing beside the video on iPad / Mac.
            if root != nil && !compact && !maximized { withAnimation { columns = .all } }
        }
        .sheet(isPresented: $showSettings) { SettingsSheet() }
        .onChange(of: maximized) { _, big in
            guard !compact else { return }
            withAnimation { columns = big ? .detailOnly : .automatic }
        }
        .onAppear {
            if maximized && !compact { columns = .detailOnly }
            // "-HaloHideSidebar YES" / "-HaloShowSidebar YES" start with the sidebar hidden / shown (screenshots).
            if UserDefaults.standard.bool(forKey: "HaloHideSidebar") { columns = .detailOnly }
            if UserDefaults.standard.bool(forKey: "HaloShowSidebar") { columns = .all }
            // Launch with "-HaloStartMode Days" (or Map) to start on that tab (screenshots, testing).
            if let m = UserDefaults.standard.string(forKey: "HaloStartMode"), let v = ViewMode(rawValue: m) { mode = v }
            if UserDefaults.standard.bool(forKey: "HaloOpenSettings") { showSettings = true }
        }
        .onChange(of: library.recordings) { _, recs in
            DetectionStore.shared.loadCached(recs)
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
    @Binding var dateFilter: DateFilter
    @Binding var peopleOnly: Bool
    /// iPad: Clips / Days / Map lives here, because the sidebar's top bar is too narrow for it.
    var mode: Binding<ViewMode>? = nil
    /// iPhone: the list's own selection (it opens the player screen). iPad / Mac: rows select on tap and
    /// draw their own selection, since the system's selected style turns the text white and adds a ring.
    var systemSelection = true
    @EnvironmentObject private var player: SyncedPlayer
    /// The recording waiting for "Delete?" to be confirmed.
    @State private var pendingDelete: Recording?
    @State private var deleteError: String?

    private var span: ClosedRange<Date>? {
        guard let a = library.recordings.map(\.floatingStart).min(),
              let b = library.recordings.map(\.floatingStart).max() else { return nil }
        return a...b
    }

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
            if let mode {
                Picker("View", selection: mode) {
                    ForEach(ViewMode.allCases) { m in Label(m.rawValue, systemImage: m.symbol).tag(m) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .disabled(library.drive == nil)
            }
            HStack(spacing: 6) {
                Menu {
                    Picker("Type", selection: $filter) {
                        ForEach(availableFilters) { f in
                            Text("\(f.rawValue) (\(library.recordings.filter { f.matches($0.category) }.count))").tag(f)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    FilterChip(icon: "line.3.horizontal.decrease", title: "Type:",
                               value: filter == .all ? "All" : filter.rawValue,
                               active: filter != .all)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Filter by type: \(filter.rawValue)")
                Button { peopleOnly.toggle() } label: {
                    Image(systemName: "figure.walk")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(peopleOnly ? Color.white : Color.haloAmber)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(peopleOnly ? Color.haloAmber : Color.haloAmber.opacity(0.1)))
                        .overlay(Capsule().strokeBorder(Color.haloAmber.opacity(peopleOnly ? 0.9 : 0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(peopleOnly ? "Showing only clips with people" : "Show only clips with people")
                #if os(macOS)
                .help("Only clips where smart review saw people")
                #endif
                Spacer(minLength: 0)
                DateFilterMenu(filter: $dateFilter, span: span)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .disabled(library.drive == nil)

            if recordings.isEmpty && !library.isScanning && library.drive != nil {
                ContentUnavailableView {
                    Label("No Matching Recordings", systemImage: "calendar.badge.exclamationmark")
                } description: {
                    if peopleOnly && DetectionStore.shared.results.isEmpty {
                        Text("No clips have been checked for people yet. Tap Find People in All Clips, or open a clip.")
                    } else {
                        Text("Nothing matches \(filter == .all ? "" : filter.rawValue + ", ")\(peopleOnly ? "with people, " : "")\(dateFilter.title.lowercased()).")
                    }
                } actions: {
                    Button("Show All") { filter = .all; dateFilter = .any; peopleOnly = false }
                }
                .frame(maxHeight: .infinity)
            } else {
                List(selection: systemSelection ? $selection : .constant(nil)) {
                    ForEach(sections) { section in
                        Section(section.title) {
                            ForEach(section.items) { rec in
                                RecordingRow(recording: rec, metadata: library.metadata[rec.id])
                                    // Keep normal text colours on the selected row (no white-on-amber).
                                    .environment(\.backgroundProminence, .standard)
                                    .tag(rec.id)
                                    .listRowInsets(EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8))
                                    .listRowBackground(SelectedRowBackground(selected: selection == rec.id))
                                    .contentShape(Rectangle())
                                    .modifier(TapToSelect(enabled: !systemSelection) { selection = rec.id })
                                    .accessibilityAddTraits(selection == rec.id ? [.isSelected, .isButton] : .isButton)
                                    .contextMenu {
                                        if !library.isSample {
                                            Button(role: .destructive) { pendingDelete = rec } label: {
                                                Label("Delete Recording…", systemImage: "trash")
                                            }
                                        }
                                    }
                                    .swipeActions(edge: .trailing) {
                                        if !library.isSample {
                                            Button(role: .destructive) { pendingDelete = rec } label: {
                                                Label("Delete", systemImage: "trash")
                                            }
                                        }
                                    }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .onKeyPress(.downArrow) { moveSelection(by: 1) }
                .onKeyPress(.upArrow) { moveSelection(by: -1) }
                // Rows slide in and out when filtering, deleting or loading a drive.
                .animation(.snappy(duration: 0.25), value: recordings.map(\.id))
                #if os(iOS)
                .listRowSpacing(2)
                .environment(\.defaultMinListRowHeight, 40)
                #endif
            }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { pendingDelete != nil },
                                                              set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { rec in
            Button("Delete \(LibraryStore.files(of: rec).count) Files", role: .destructive) { delete(rec) }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { rec in
            Text("\(rec.category.displayName) from \(Format.full(rec.floatingStart)), \(LibraryStore.files(of: rec).count) video files (\(ByteCountFormatter.string(fromByteCount: LibraryStore.size(of: rec), countStyle: .file))), will be permanently removed from the drive. This can't be undone.")
        }
        .alert("Couldn't Delete", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    private var deleteTitle: String { "Delete this recording?" }

    /// Arrow keys: the next or previous row in list order.
    private func moveSelection(by step: Int) -> KeyPress.Result {
        let ordered = sections.flatMap(\.items)
        guard !ordered.isEmpty else { return .ignored }
        let i = ordered.firstIndex { $0.id == selection } ?? (step > 0 ? -1 : ordered.count)
        let j = min(max(i + step, 0), ordered.count - 1)
        selection = ordered[j].id
        return .handled
    }

    private func delete(_ rec: Recording) {
        pendingDelete = nil
        // Let go of the files first if they're playing.
        if player.recordingID == rec.id {
            if selection == rec.id { selection = nil }
            player.unload()
        }
        do { try library.delete(rec) } catch { deleteError = error.localizedDescription }
    }
}

struct DriveHeader: View {
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        if library.isSample {
            VStack(alignment: .leading, spacing: 6) {
                Label("Sample videos", systemImage: "play.rectangle.on.rectangle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.haloAccent)
                Text("Saved clips from all four cameras: a country road near Gilroy and I-15 in the Nevada desert. Plug in your drive to see your own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Close Sample") { library.close() }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered).tint(.haloAmber).foregroundStyle(Color.haloAccent)
                    .controlSize(.small)
            }
        } else if let drive = library.drive {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Label(drive.displayName, systemImage: "externaldrive.fill")
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button { library.eject() } label: {
                        Label("Eject", systemImage: "eject.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered).tint(.haloAmber).foregroundStyle(Color.haloAccent)
                    .controlSize(.small)
                    #if os(macOS)
                    .help("Stop using the drive and eject it, so it's safe to unplug")
                    #endif
                }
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
                if !library.isScanning && !library.recordings.isEmpty {
                    FindPeopleRow()
                        .padding(.top, 4)
                }
            }
        } else {
            Text("No drive open").foregroundStyle(.secondary)
        }
    }
}

/// "Find People" over the whole drive, with progress while it runs.
struct FindPeopleRow: View {
    @EnvironmentObject private var library: LibraryStore
    @AppStorage(PeopleScope.key) private var scopeRaw = PeopleScope.gearGuard.rawValue
    @ObservedObject private var detections = DetectionStore.shared

    var body: some View {
        let scope = PeopleScope(rawValue: scopeRaw) ?? .gearGuard
        let inScope = library.recordings.filter { scope.includes($0.category) }
        let reviewed = inScope.filter { detections.results[$0.id] != nil }
        let withPeople = reviewed.filter { detections.results[$0.id]?.hasPeople == true }.count
        if let batch = detections.batch {
            HStack(spacing: 8) {
                ProgressView(value: Double(batch.done), total: Double(max(batch.total, 1)))
                    .frame(maxWidth: 120)
                Text("Looking for people… \(batch.done)/\(batch.total)")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Stop") { detections.cancelAll() }
                    .font(.caption).buttonStyle(.borderless)
            }
        } else if inScope.isEmpty {
            Text("No \(scope.noun) on this drive to check for people.")
                .font(.caption).foregroundStyle(.secondary)
        } else if reviewed.count < inScope.count {
            Button {
                detections.analyzeAll(inScope, metadata: library.metadata)
            } label: {
                Label("Find People in \(scope.clipsName) (\(inScope.count - reviewed.count))", systemImage: "figure.walk.circle")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered).tint(.haloAmber).foregroundStyle(Color.haloAccent)
            .controlSize(.small)
            .help("Looks through these clips on this device for people and animals. Nothing is uploaded. Choose which clips in Settings.")
        } else {
            Label("\(withPeople) of \(reviewed.count) \(scope.noun) with people",
                  systemImage: "figure.walk")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct RecordingRow: View {
    static let shortDay = FloatingTime.formatter("MMM d")
    let recording: Recording
    let metadata: RecordingMetadata?
    @ObservedObject private var detections = DetectionStore.shared

    var body: some View {
        HStack(spacing: 10) {
            ThumbnailImage(kind: .frame, recording: recording, location: nil,
                           placeholderSymbol: recording.category.symbolName)
                .frame(width: 84, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topLeading) {
                    Image(systemName: recording.category.symbolName)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(recording.category.color, in: Circle())
                        .padding(4)
                }
                .overlay(alignment: .topTrailing) {
                    // Smart review found someone (or an animal) in this clip.
                    if let r = detections.results[recording.id], r.hasPeople || r.hasAnimals {
                        HStack(spacing: 2) {
                            if r.hasPeople { Image(systemName: "figure.walk") }
                            if r.hasAnimals { Image(systemName: "pawprint.fill") }
                        }
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(height: 20)
                        .background(Color.haloGlacier, in: Capsule())
                        .padding(4)
                        .accessibilityLabel(r.hasPeople ? "Person seen" : "Animal seen")
                    }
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
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Format.time(recording.floatingStart))
                        .font(.subheadline.weight(.semibold))
                        .fixedSize()
                    Text(Self.shortDay.string(from: recording.floatingStart))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Spacer(minLength: 2)
                    RecordingSizeText(recording: recording)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                HStack(spacing: 6) {
                    CategoryPill(category: recording.category)
                    CameraSetText(cameras: recording.cameras)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let r = detections.results[recording.id], r.hasPeople || r.hasAnimals {
                    // Who was seen, and by which cameras: "🚶 Front, Left".
                    HStack(spacing: 8) {
                        if r.hasPeople {
                            Label(r.cameras(for: .person).map(CameraText.short).joined(separator: ", "), systemImage: "figure.walk")
                        }
                        if r.hasAnimals {
                            Label(r.cameras(for: .animal).map(CameraText.short).joined(separator: ", "), systemImage: "pawprint.fill")
                        }
                    }
                    .labelStyle(.titleAndIcon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.haloGlacier)
                    .accessibilityLabel((r.hasPeople ? "Person seen by " + r.cameras(for: .person).map(\.displayName).joined(separator: ", ") : "")
                                        + (r.hasAnimals ? " Animal seen by " + r.cameras(for: .animal).map(\.displayName).joined(separator: ", ") : ""))
                }
                RowAddressText(coordinate: metadata?.location)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 0)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Welcome

struct WelcomeView: View {
    #if os(iOS)
    private let hint = "Plug the drive into your iPhone or iPad, tap Open Drive, and choose it under Locations."
    #else
    private let hint = "Plug in the drive, or choose a folder you copied from it."
    #endif
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        // Scrolls on small screens instead of squeezing the text into "…".
        ScrollView {
        VStack(spacing: 20) {
            HaloMark()
                .frame(width: 120, height: 120)
            VStack(spacing: 6) {
                Text(HaloText.appName)
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                Text(HaloText.tagline)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let notice = library.notice {
                // The last drive isn't here (unplugged, or disconnected while open).
                let noDrive = notice == LibraryStore.noDriveNotice
                VStack(spacing: 10) {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            if noDrive { Text(LibraryStore.noDriveTitle).font(.headline) }
                            Text(notice).font(.callout)
                        }
                    } icon: {
                        Image(systemName: "externaldrive.badge.exclamationmark")
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: 420)
                .background(Color.haloAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.haloAmber.opacity(0.5)))
            }
            Button {
                library.openDriveFromWelcome()
            } label: {
                Label("Open Drive", systemImage: "externaldrive.fill")
                    .font(.headline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent).tint(.haloAmber)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            if LibraryStore.sampleDriveURL != nil {
                Button {
                    library.openSample()
                } label: {
                    Label("Try Sample Videos", systemImage: "play.rectangle.on.rectangle")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.bordered).tint(.haloAmber).foregroundStyle(Color.haloAccent)
                .controlSize(.large)
                .help("A short clip from all four cameras, to try Halo without a drive")
            }
            Text(hint + " Everything stays on this device.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)   // wrap, never "…"
                .frame(maxWidth: 380)
            Spacer().frame(height: 10)
            Text(HaloText.disclaimer)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
    }
}

/// The app's mark: a glowing amber ring around a top-down truck, as in the icon.
struct HaloMark: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: s * 0.24, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x1A1F27), .haloNight], startPoint: .top, endPoint: .bottom))
                Circle()
                    .stroke(Color.haloAmber, lineWidth: s * 0.07)
                    .frame(width: s * 0.62, height: s * 0.62)
                    .shadow(color: .haloAmber.opacity(0.8), radius: s * 0.06)
                TruckTopShape()
                    .fill(.white.opacity(0.92), style: FillStyle(eoFill: true))
                    .frame(width: s * 0.16, height: s * 0.32)
            }
            .frame(width: s, height: s)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - Helpers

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


/// Tap-to-select for rows on iPad and Mac. Left off entirely on a phone: even a tap gesture that does
/// nothing takes the tap away from the List, which then never selects the row.
private struct TapToSelect: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    func body(content: Content) -> some View {
        if enabled { content.onTapGesture(perform: action) } else { content }
    }
}
