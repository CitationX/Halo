import Foundation
import HaloCore
#if os(macOS)
import AppKit
#endif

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
    /// Shown on the welcome screen, e.g. "“RIVIAN” isn't plugged in."
    @Published public private(set) var notice: String?

    private static let bookmarkKey = "lastDriveBookmark"
    private static let nameKey = "lastDriveName"
    /// The folder we are holding security-scoped access to (needed on iOS, harmless on the Mac).
    private var scopedURL: URL?
    private var volumeObservers: [NSObjectProtocol] = []

    /// Name of the last real drive opened, for messages.
    public var lastDriveName: String? { UserDefaults.standard.string(forKey: Self.nameKey) }
    public var hasLastDrive: Bool { UserDefaults.standard.data(forKey: Self.bookmarkKey) != nil }

    public init() {
        #if os(macOS)
        // Open a Rivian drive as soon as it's plugged in; notice when the open one is ejected.
        let center = NSWorkspace.shared.notificationCenter
        volumeObservers.append(center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            MainActor.assumeIsolated { self?.volumeMounted(url) }
        })
        volumeObservers.append(center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] note in
            guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            MainActor.assumeIsolated { self?.volumeUnmounted(url) }
        })
        #endif
    }

    #if os(macOS)
    private func volumeMounted(_ url: URL) {
        guard drive == nil || isSample, DriveScanner.driveInfo(at: url).looksLikeRivianDrive else { return }
        open(url)
    }

    private func volumeUnmounted(_ url: URL) {
        guard let root = drive?.root, !isSample, root.standardizedFileURL.path.hasPrefix(url.standardizedFileURL.path) else { return }
        driveWentAway()
    }
    #endif

    /// Called when the app comes back to the front (iOS): if the open drive was unplugged, say so;
    /// if no drive is open and the last one is back, open it.
    public func checkDrive() {
        if let root = drive?.root, !isSample {
            if !Self.isReachable(root) { driveWentAway() }
        } else if drive == nil, hasLastDrive {
            restoreLastDrive(quietly: true)
        }
    }

    private func driveWentAway() {
        let name = drive?.root.lastPathComponent ?? lastDriveName ?? "The drive"
        close()
        notice = "“\(name)” was disconnected. Plug it back in, then tap Try Again."
    }

    /// Try the last drive again (Try Again button, launch, coming back to the app).
    /// `quietly`: a background re-check; leaves the current message alone if the drive still isn't there.
    public func restoreLastDrive(quietly: Bool = false) {
        guard let url = resolveBookmark(), Self.isReachable(url) else {
            if !quietly {
                notice = "“\(lastDriveName ?? "Your drive")” isn't plugged in. Plug it in, then tap Try Again, or open another drive."
            }
            return
        }
        open(url, restoring: true)
    }

    /// The folder is there and readable (an unplugged drive's old path can linger, empty).
    static func isReachable(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return !contents.isEmpty
    }

    /// Command-line path first (for `swift run HaloMac <path>`), then a plugged-in Rivian drive (Mac),
    /// then the last drive opened.
    public func openInitialDrive() {
        guard drive == nil else { return }
        // Launch with "-HaloOpenSample YES" to start on the sample (screenshots, App Review notes).
        if UserDefaults.standard.bool(forKey: "HaloOpenSample") {
            openSample()
            return
        }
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
        if hasLastDrive { restoreLastDrive() }
    }

    #if os(macOS)
    /// Mounted volumes that look like a Rivian drive.
    static func detectRivianVolumes() -> [URL] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return volumes.filter { DriveScanner.driveInfo(at: $0).looksLikeRivianDrive }
    }
    #endif

    public func chooseDrive() { isPickingDrive = true }

    /// True while the built-in sample is open rather than a real drive.
    @Published public private(set) var isSample = false

    /// The sample clip shipped inside the app, laid out like a real drive.
    public static var sampleDriveURL: URL? {
        Bundle.module.url(forResource: "SampleDrive", withExtension: nil)
    }

    public func openSample() {
        guard let url = Self.sampleDriveURL else {
            errorMessage = "The sample videos are missing from this build."
            return
        }
        open(url)
    }

    /// Back to the welcome screen (used to leave the sample).
    public func close() {
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
        drive = nil
        recordings = []
        metadata = [:]
        isScanning = false
        isSample = false
        errorMessage = nil
    }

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

    public func open(_ url: URL) { open(url, restoring: false) }

    /// `restoring`: reopening the last drive by itself; if it turns out empty, go back to the welcome
    /// screen with a note instead of showing an empty list.
    private func open(_ url: URL, restoring: Bool) {
        notice = nil
        if scopedURL != url {
            scopedURL?.stopAccessingSecurityScopedResource()
            scopedURL = url.startAccessingSecurityScopedResource() ? url : nil
        }
        let info = DriveScanner.driveInfo(at: url)
        drive = info
        recordings = []
        metadata = [:]
        isScanning = true
        isSample = url.standardizedFileURL == Self.sampleDriveURL?.standardizedFileURL
        errorMessage = info.looksLikeRivianDrive ? nil :
            "This folder doesn't look like a Rivian drive (no RoadCam, GearGuardVideo or riv_video_data.txt). Showing any Rivian video files found inside it."
        // Remember real drives only, so the app doesn't reopen the sample next time.
        if !isSample { saveBookmark(for: url) }

        Task {
            let found = await Task.detached(priority: .userInitiated) { DriveScanner.scan(root: url) }.value
            guard self.drive?.root == url else { return }
            if restoring && found.isEmpty {
                let name = url.lastPathComponent
                self.close()
                self.notice = "No videos found on “\(name)”. It may not be plugged in. Plug it in, then tap Try Again."
                return
            }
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
            UserDefaults.standard.set(url.lastPathComponent, forKey: Self.nameKey)
        }
    }

    private func resolveBookmark() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        if stale, Self.isReachable(url) { saveBookmark(for: url) }   // refresh while we can
        return url
    }
}
