import Foundation
import HaloCore

/// Holds the open drive, its recordings and their metadata.
@MainActor
public final class LibraryStore: ObservableObject {
    @Published public private(set) var drive: DriveInfo?
    @Published public private(set) var recordings: [Recording] = []
    @Published public private(set) var metadata: [Recording.ID: RecordingMetadata] = [:]
    @Published public private(set) var isScanning = false
    @Published public var errorMessage: String?
    /// Set to true to show the folder picker (the screens attach `.fileImporter` to this).
    @Published public var isPickingDrive = false

    private static let bookmarkKey = "lastDriveBookmark"
    /// The folder we are holding security-scoped access to (needed on iOS, harmless on the Mac).
    private var scopedURL: URL?

    public init() {}

    /// Command-line path first (for `swift run HaloMac <path>`), then a plugged-in Rivian drive (Mac),
    /// then the last drive opened.
    public func openInitialDrive() {
        guard drive == nil else { return }
        let fm = FileManager.default
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if let path = args.first, fm.fileExists(atPath: path) {
            open(URL(fileURLWithPath: path))
            return
        }
        #if os(macOS)
        if let volume = Self.detectRivianVolumes().first {
            open(volume)
            return
        }
        #endif
        if let url = restoreBookmark() { open(url) }
    }

    #if os(macOS)
    /// Mounted volumes that look like a Rivian drive.
    static func detectRivianVolumes() -> [URL] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return volumes.filter { DriveScanner.driveInfo(at: $0).looksLikeRivianDrive }
    }
    #endif

    public func chooseDrive() { isPickingDrive = true }

    public func rescan() {
        if let root = drive?.root { open(root) }
    }

    /// Result of the folder picker.
    public func handlePicked(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url): open(url)
        case .failure(let error): errorMessage = "Couldn't open that folder: \(error.localizedDescription)"
        }
    }

    public func open(_ url: URL) {
        if scopedURL != url {
            scopedURL?.stopAccessingSecurityScopedResource()
            scopedURL = url.startAccessingSecurityScopedResource() ? url : nil
        }
        let info = DriveScanner.driveInfo(at: url)
        drive = info
        recordings = []
        metadata = [:]
        isScanning = true
        errorMessage = info.looksLikeRivianDrive ? nil :
            "This folder doesn't look like a Rivian drive (no RoadCam, GearGuardVideo or riv_video_data.txt). Showing any Rivian video files found inside it."
        saveBookmark(for: url)

        Task {
            let found = await Task.detached(priority: .userInitiated) { DriveScanner.scan(root: url) }.value
            guard self.drive?.root == url else { return }
            self.recordings = found
            // Header reads are quick (only the moov box), so read them all in the background.
            let metas = await Task.detached(priority: .utility) {
                await withTaskGroup(of: (String, RecordingMetadata).self) { group in
                    for rec in found {
                        group.addTask { (rec.id, DriveScanner.loadMetadata(for: rec)) }
                    }
                    var out: [String: RecordingMetadata] = [:]
                    for await (id, meta) in group { out[id] = meta }
                    return out
                }
            }.value
            guard self.drive?.root == url else { return }
            self.metadata = metas
            self.isScanning = false
        }
    }

    private func saveBookmark(for url: URL) {
        if let data = try? url.bookmarkData() {
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
    }

    private func restoreBookmark() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        // The drive may be unplugged; only reopen it if it's there.
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
