import Foundation

/// The cameras Rivian records. Raw values match the camera part of the file name.
public enum CameraPosition: String, CaseIterable, Codable, Sendable, Comparable {
    case frontCenter, rearCenter, sideLeft, sideRight, gearGuard

    public var displayName: String {
        switch self {
        case .frontCenter: return "Front"
        case .rearCenter: return "Rear"
        case .sideLeft: return "Left"
        case .sideRight: return "Right"
        case .gearGuard: return "Gear Guard"
        }
    }

    /// Order used in the grid: front, rear, left, right, then the Gear Guard camera.
    public var sortIndex: Int { CameraPosition.allCases.firstIndex(of: self)! }

    public static func < (a: CameraPosition, b: CameraPosition) -> Bool { a.sortIndex < b.sortIndex }

    /// Matches the camera name in a file name, ignoring case.
    public init?(fileToken: String) {
        guard let match = CameraPosition.allCases.first(where: { $0.rawValue.lowercased() == fileToken.lowercased() })
        else { return nil }
        self = match
    }
}

/// Which part of the drive a recording came from.
public enum ClipCategory: String, CaseIterable, Codable, Sendable {
    case drive, saved, gearGuardEvent, gearGuardIncident, gearGuardStarred, gearGuardOther
    case incident, launch, export, other

    public var displayName: String {
        switch self {
        case .drive: return "Drives"
        case .saved: return "Saved Clips"
        case .gearGuardEvent: return "Gear Guard Events"
        case .gearGuardIncident: return "Gear Guard Incidents"
        case .gearGuardStarred: return "Gear Guard Starred"
        case .gearGuardOther: return "Gear Guard"
        case .incident: return "Incident Cam"
        case .launch: return "Launch Cam"
        case .export: return "Exports"
        case .other: return "Other"
        }
    }

    public var symbolName: String {
        switch self {
        case .drive: return "car.side"
        case .saved: return "square.and.arrow.down.fill"   // saved from the truck (not "marked by you")
        case .gearGuardEvent, .gearGuardOther: return "shield.lefthalf.filled"
        case .gearGuardIncident: return "exclamationmark.shield.fill"
        case .gearGuardStarred: return "star.fill"
        case .incident: return "exclamationmark.triangle.fill"
        case .launch: return "bolt.fill"
        case .export: return "square.and.arrow.up"
        case .other: return "film"
        }
    }

    /// Works out the category from a file's folder path, relative to the drive root.
    /// Returns the category and how many leading path components make up its root folder.
    public static func classify(folderComponents c: [String]) -> (ClipCategory, rootDepth: Int) {
        let lower = c.map { $0.lowercased() }
        func idx(_ name: String) -> Int? { lower.firstIndex(of: name.lowercased()) }

        if let i = idx("DriveStream") { return (.drive, i + 1) }
        if let i = idx("SaveClips") { return (.saved, i + 1) }
        if let g = idx("GearGuardVideo") {
            let rest = Array(lower.dropFirst(g + 1))
            switch rest.first {
            case "events": return (.gearGuardEvent, g + 2)
            case "incidents": return (.gearGuardIncident, g + 2)
            case "starred": return (.gearGuardStarred, g + 2)
            default: return (.gearGuardOther, g + 1)
            }
        }
        if let i = idx("IncidentCam") { return (.incident, i + 1) }
        if let i = idx("LaunchCam") { return (.launch, i + 1) }
        if let i = idx("VideoExport") { return (.export, i + 1) }
        return (.other, c.count)
    }
}

public struct Coordinate: Hashable, Codable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double?

    public init(latitude: Double, longitude: Double, altitude: Double? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
    }
}

/// One moment in time: the files from each camera that share a timestamp.
public struct ClipSegment: Identifiable, Hashable, Sendable {
    /// Relative folder plus timestamp, e.g. "RoadCam/SaveClips/01_08_26_094745".
    public var id: String
    /// The timestamp part of the file name, e.g. "01_08_26_094745".
    public var timestampKey: String
    /// The car's local wall-clock time from the file name, stored as if it were GMT.
    /// Format it with `FloatingTime` so it shows exactly what the car recorded.
    public var floatingStart: Date
    public var files: [CameraPosition: URL]

    public var cameras: [CameraPosition] { files.keys.sorted() }
    /// The file to read shared metadata (location, timestamps) from.
    public var primaryFile: URL? { files[.frontCenter] ?? files.values.sorted { $0.path < $1.path }.first }
}

/// Something you can play: one saved clip, one Gear Guard event, or one drive made of many segments.
public struct Recording: Identifiable, Hashable, Sendable {
    public var id: String
    public var category: ClipCategory
    public var segments: [ClipSegment]
    /// Folder holding the files, relative to the drive root.
    public var relativeFolder: String

    public var floatingStart: Date { segments.first?.floatingStart ?? .distantPast }
    public var cameras: [CameraPosition] {
        Array(Set(segments.flatMap { $0.files.keys })).sorted()
    }
    public var fileCount: Int { segments.reduce(0) { $0 + $1.files.count } }
}

/// What we learn by reading the MP4 headers of a recording.
public struct RecordingMetadata: Hashable, Sendable {
    /// Length of each segment in seconds, in the same order as `Recording.segments`.
    public var segmentDurations: [Double]
    /// GPS point of each segment, if the file had one.
    public var segmentLocations: [Coordinate?]
    /// The car's offset from UTC, worked out from file name time vs. the MP4's UTC creation time.
    public var utcOffsetSeconds: Int?
    /// Seconds from the start of the recording to the moment that triggered it (the save button,
    /// a Gear Guard event, an incident). Nil for continuous drives and files without a usable timestamp.
    public var triggerTime: Double?

    public var totalDuration: Double { segmentDurations.reduce(0, +) }
    public var location: Coordinate? { segmentLocations.compactMap { $0 }.first }
    public var route: [Coordinate] { segmentLocations.compactMap { $0 } }

    public init(segmentDurations: [Double], segmentLocations: [Coordinate?], utcOffsetSeconds: Int?,
                triggerTime: Double? = nil) {
        self.segmentDurations = segmentDurations
        self.segmentLocations = segmentLocations
        self.utcOffsetSeconds = utcOffsetSeconds
        self.triggerTime = triggerTime
    }
}

/// Facts about the drive itself.
public struct DriveInfo: Hashable, Sendable {
    public var root: URL
    /// From riv_video_data.txt, e.g. "rivian signature2025-05-31 : 16:41:53".
    public var signatureText: String?
    public var setupDate: Date?
    public var looksLikeRivianDrive: Bool
}

extension DriveInfo {
    /// A name to show for the drive. iPadOS and iOS often label a USB drive with its volume ID
    /// (e.g. "E914D4C0-F2ED-3D4C-A…"); show "Rivian Drive" for that, or "Drive" if it isn't one.
    public var displayName: String {
        let name = root.lastPathComponent
        let idPattern = #"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"#
        let shortID = #"^[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}$"#   // FAT32 serials
        if name.isEmpty || name == "/" || name.range(of: idPattern, options: .regularExpression) != nil
            || name.range(of: shortID, options: .regularExpression) != nil {
            return looksLikeRivianDrive ? "Rivian Drive" : "Drive"
        }
        return name
    }
}
