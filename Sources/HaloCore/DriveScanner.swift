import Foundation

public enum DriveScanner {
    /// Folders Android creates on any drive. Never contain Rivian video.
    static let ignoredTopLevel: Set<String> = ["lost.dir", "movies", "music", "pictures", ".trashes", ".spotlight-v100", ".fseventsd"]

    public static func driveInfo(at root: URL) -> DriveInfo {
        let fm = FileManager.default
        let sigURL = root.appendingPathComponent("riv_video_data.txt")
        let sig = (try? String(contentsOf: sigURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = ["RoadCam", "GearGuardVideo", "IncidentCam", "LaunchCam", "DriveCam"]
        let hasFolders = known.contains { fm.fileExists(atPath: root.appendingPathComponent($0).path) }
        return DriveInfo(root: root,
                         signatureText: sig,
                         setupDate: sig.flatMap(DriveSignature.parseDate),
                         looksLikeRivianDrive: sig != nil || hasFolders)
    }

    /// Finds every Rivian camera file under `root` and groups them into recordings.
    public static func scan(root: URL) -> [Recording] {
        let fm = FileManager.default
        let rootPath = root.standardizedFileURL.path
        guard let walker = fm.enumerator(at: root,
                                         includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }

        // group key -> (category, relative folder, segments by timestamp)
        struct Group {
            var category: ClipCategory
            var folder: String
            var segments: [String: ClipSegment] = [:]
        }
        var groups: [String: Group] = [:]

        for case let url as URL in walker {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                if walker.level == 1, ignoredTopLevel.contains(url.lastPathComponent.lowercased()) {
                    walker.skipDescendants()
                }
                continue
            }
            guard let parsed = ParsedFileName.parse(url.lastPathComponent) else { continue }

            let folderURL = url.deletingLastPathComponent().standardizedFileURL
            var rel = String(folderURL.path.dropFirst(rootPath.count))
            if rel.hasPrefix("/") { rel.removeFirst() }
            let comps = rel.split(separator: "/").map(String.init)
            let (category, rootDepth) = ClipCategory.classify(folderComponents: comps)

            // Files directly in a category folder (e.g. SaveClips) are one recording per timestamp.
            // Files in a subfolder (e.g. DriveStream/<session>) are one recording per subfolder.
            let groupFolder: String
            let groupKey: String
            if comps.count > rootDepth {
                groupFolder = comps.prefix(rootDepth + 1).joined(separator: "/")
                groupKey = groupFolder
            } else {
                groupFolder = rel
                groupKey = rel + "/" + parsed.timestampKey
            }

            var group = groups[groupKey] ?? Group(category: category, folder: groupFolder)
            let segID = rel + "/" + parsed.timestampKey
            var seg = group.segments[segID] ?? ClipSegment(id: segID, timestampKey: parsed.timestampKey,
                                                         floatingStart: parsed.floatingDate, files: [:])
            // If both "x_video_front.mp4" and "x_video_front_t.mp4" exist, keep the original.
            if parsed.suffix == nil || seg.files[parsed.camera] == nil {
                seg.files[parsed.camera] = url
            }
            group.segments[segID] = seg
            groups[groupKey] = group
        }

        return groups.map { key, g in
            Recording(id: key,
                      category: g.category,
                      segments: g.segments.values.sorted { $0.floatingStart < $1.floatingStart },
                      relativeFolder: g.folder)
        }
        .sorted { $0.floatingStart > $1.floatingStart }   // newest first
    }

    /// Reads durations, GPS points and the UTC offset for a recording.
    public static func loadMetadata(for recording: Recording) -> RecordingMetadata {
        var durations: [Double] = []
        var locations: [Coordinate?] = []
        var offset: Int?
        var trigger: Double?
        var elapsed = 0.0
        for seg in recording.segments {
            let info = seg.primaryFile.flatMap { try? MP4Metadata.read(url: $0) }
            let duration = info?.duration ?? 0
            durations.append(duration)
            locations.append(info?.location)
            if let created = info?.creationDate, let segOffset = utcOffset(floatingStart: seg.floatingStart, utcCreation: created) {
                if offset == nil { offset = segOffset }
                if recording.category != .drive,
                   let t = triggerOffset(floatingStart: seg.floatingStart, utcCreation: created,
                                         utcOffsetSeconds: segOffset, duration: duration) {
                    trigger = elapsed + t
                }
            }
            elapsed += duration
        }
        return RecordingMetadata(segmentDurations: durations, segmentLocations: locations, utcOffsetSeconds: offset,
                                 triggerTime: trigger)
    }

    /// Seconds into a clip at which it was triggered.
    ///
    /// Saved clips, Incident Cam and Gear Guard clips keep the footage leading up to the trigger plus about
    /// 14 s after it, and the MP4's UTC creation time is the trigger moment (1 s resolution): across real
    /// clips of 30 to 120 s it always lands about 14 s before the end.
    public static func triggerOffset(floatingStart: Date, utcCreation: Date, utcOffsetSeconds: Int, duration: Double) -> Double? {
        let localCreation = utcCreation.addingTimeInterval(TimeInterval(utcOffsetSeconds))
        let t = localCreation.timeIntervalSince(floatingStart)
        guard duration > 0, t > 0, t <= duration + 1 else { return nil }
        return min(t, duration)
    }

    /// The file name holds local time; the MP4 header holds UTC (written when the file was finished,
    /// a little after the clip started). Rounding the difference to 15 minutes gives the time zone.
    public static func utcOffset(floatingStart: Date, utcCreation: Date) -> Int? {
        let diff = floatingStart.timeIntervalSince(utcCreation)   // local - UTC
        // Re-packaged files (e.g. Gear Guard "_t" clips) copy local time into the UTC field.
        // A real recording is always finished some seconds after it started, so an exact match is not usable.
        if abs(diff) < 1 { return nil }
        let rounded = Int((diff / 900).rounded()) * 900
        guard abs(rounded) <= 14 * 3600, abs(Double(rounded) - diff) < 600 else { return nil }
        return rounded
    }
}
