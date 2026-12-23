import Foundation
import Testing
@testable import HaloCore

private let fmt = FloatingTime.formatter("yyyy-MM-dd HH:mm:ss")

@Test func findsTriggerInSavedClip() throws {
    // Real clip 01_08_26_094745: starts 09:47:45 local (UTC-8), MP4 created 17:49:31Z, 120 s long.
    let start = fmt.date(from: "2026-01-08 09:47:45")!
    let created = fmt.date(from: "2026-01-08 17:49:31")!
    let t = try #require(DriveScanner.triggerOffset(floatingStart: start, utcCreation: created,
                                                    utcOffsetSeconds: -8 * 3600, duration: 120))
    #expect(t == 106)
}

@Test func findsTriggerInShortClip() throws {
    // Real Incident Cam clip 02_05_26_092747: 29.7 s long, created 15 s in.
    let start = fmt.date(from: "2026-02-05 09:27:47")!
    let created = fmt.date(from: "2026-02-05 17:28:02")!
    let t = try #require(DriveScanner.triggerOffset(floatingStart: start, utcCreation: created,
                                                    utcOffsetSeconds: -8 * 3600, duration: 29.7))
    #expect(t == 15)
}

@Test func noTriggerOutsideTheClip() {
    let start = fmt.date(from: "2026-01-08 09:47:45")!
    let late = fmt.date(from: "2026-01-08 17:55:00")!     // 7 min after the start of a 2 min clip
    #expect(DriveScanner.triggerOffset(floatingStart: start, utcCreation: late, utcOffsetSeconds: -8 * 3600, duration: 120) == nil)
}
