import Foundation
import Testing
@testable import HaloCore

@Test func parsesRivianFileName() throws {
    let p = try #require(ParsedFileName.parse("01_08_26_094745_video_frontCenter.mp4"))
    #expect(p.camera == .frontCenter)
    #expect(p.timestampKey == "01_08_26_094745")
    #expect(FloatingTime.formatter("yyyy-MM-dd HH:mm:ss").string(from: p.floatingDate) == "2026-01-08 09:47:45")
}

@Test func rejectsOtherFiles() {
    #expect(ParsedFileName.parse("benchmark.log") == nil)
    #expect(ParsedFileName.parse("._01_08_26_094745_video_frontCenter.mp4") == nil)
    #expect(ParsedFileName.parse("01_08_26_094745_video_unknownCam.mp4") == nil)
    #expect(ParsedFileName.parse("13_08_26_094745_video_frontCenter.mp4") == nil)
}

@Test func parsesSuffixedGearGuardFile() throws {
    let p = try #require(ParsedFileName.parse("10_10_26_235521_video_sideRight_t.mp4"))
    #expect(p.camera == .sideRight)
    #expect(p.suffix == "t")
    #expect(ParsedFileName.parse("10_10_26_235521_video_sideRight.mp4")?.suffix == nil)
}

@Test func ignoresCopiedUTCTimestamp() {
    let fmt = FloatingTime.formatter("yyyy-MM-dd HH:mm:ss")
    let t = fmt.date(from: "2026-10-10 23:55:21")!
    #expect(DriveScanner.utcOffset(floatingStart: t, utcCreation: t) == nil)
    #expect(ISO6709.parse("+37.7361-122.101")?.longitude == -122.101)
}

@Test func parsesAllCameras() {
    for cam in ["frontCenter", "rearCenter", "sideLeft", "sideRight", "gearGuard", "GEARGUARD"] {
        #expect(ParsedFileName.parse("05_31_25_190515_video_\(cam).mp4") != nil)
    }
}

@Test func parsesISO6709() throws {
    let c = try #require(ISO6709.parse("+37.4119-121.9564/"))
    #expect(c.latitude == 37.4119)
    #expect(c.longitude == -121.9564)
    #expect(c.altitude == nil)
    let c2 = try #require(ISO6709.parse("-33.8688+151.2093+012.5/"))
    #expect(c2.latitude == -33.8688 && c2.longitude == 151.2093 && c2.altitude == 12.5)
    #expect(ISO6709.parse("+00.0000+000.0000/") == nil)
    #expect(ISO6709.parse("garbage") == nil)
}

@Test func parsesDriveSignature() throws {
    let d = try #require(DriveSignature.parseDate("rivian signature2025-05-31 : 16:41:53"))
    #expect(FloatingTime.formatter("yyyy-MM-dd HH:mm:ss").string(from: d) == "2025-05-31 16:41:53")
}

@Test func classifiesFolders() {
    #expect(ClipCategory.classify(folderComponents: ["RoadCam", "SaveClips"]) == (.saved, 2))
    #expect(ClipCategory.classify(folderComponents: ["RoadCam", "DriveStream", "01_08_26_094745"]) == (.drive, 2))
    #expect(ClipCategory.classify(folderComponents: ["DriveCam", "DriveStream", "x"]) == (.drive, 2))
    #expect(ClipCategory.classify(folderComponents: ["GearGuardVideo", "Events"]) == (.gearGuardEvent, 2))
    #expect(ClipCategory.classify(folderComponents: ["GearGuardVideo", "Starred", "e1"]) == (.gearGuardStarred, 2))
    #expect(ClipCategory.classify(folderComponents: ["IncidentCam"]) == (.incident, 1))
}

@Test func computesUTCOffset() {
    let fmt = FloatingTime.formatter("yyyy-MM-dd HH:mm:ss")
    let local = fmt.date(from: "2026-01-08 09:47:45")!
    let utc = fmt.date(from: "2026-01-08 17:49:31")!   // from the MP4 header
    #expect(DriveScanner.utcOffset(floatingStart: local, utcCreation: utc) == -8 * 3600)
}

@Test func scansFolderLayout() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("gg-test-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let files = [
        "RoadCam/SaveClips/01_08_26_094745_video_frontCenter.mp4",
        "RoadCam/SaveClips/01_08_26_094745_video_rearCenter.mp4",
        "RoadCam/SaveClips/01_28_26_085041_video_frontCenter.mp4",
        "RoadCam/DriveStream/02_01_26_100000/02_01_26_100000_video_frontCenter.mp4",
        "RoadCam/DriveStream/02_01_26_100000/02_01_26_100200_video_frontCenter.mp4",
        "LOST.DIR/01_08_26_094745_video_frontCenter.mp4",
        "Movies/whatever.mp4",
    ]
    for f in files {
        let u = root.appendingPathComponent(f)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: u)
    }
    let recs = DriveScanner.scan(root: root)
    #expect(recs.count == 3)
    let drive = try #require(recs.first { $0.category == .drive })
    #expect(drive.segments.count == 2)
    let saved = recs.filter { $0.category == .saved }
    #expect(saved.count == 2)
    #expect(saved.contains { $0.cameras == [.frontCenter, .rearCenter] })
}


@Test func parsesNumberedDriveStreamFileNames() throws {
    // Newer DriveStream layout: no "_video_", a part number at the end.
    let p = try #require(ParsedFileName.parse("10_03_26_111300_frontCenter_001.mp4"))
    #expect(p.camera == .frontCenter)
    #expect(p.timestampKey == "10_03_26_111300_001")
    #expect(p.suffix == nil)
    let q = try #require(ParsedFileName.parse("10_03_26_111300_sideLeft_002.mp4"))
    #expect(q.timestampKey == "10_03_26_111300_002")
    #expect(q.floatingDate > p.floatingDate)
    #expect(ParsedFileName.parse("10_03_26_111300_frontCenter.mp4") == nil)
}
