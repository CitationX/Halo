import Foundation
import Testing
@testable import HaloCore

@Test func driveNameHidesVolumeIDs() {
    func info(_ path: String, rivian: Bool = true) -> DriveInfo {
        DriveInfo(root: URL(fileURLWithPath: path), signatureText: nil, setupDate: nil, looksLikeRivianDrive: rivian)
    }
    #expect(info("/private/var/mobile/Library/LiveFiles/com.apple.filesystems.userfsd/E914D4C0-F2ED-3D4C-A1B2-0123456789AB").displayName == "Rivian Drive")
    #expect(info("/Volumes/1A2B-3C4D").displayName == "Rivian Drive")
    #expect(info("/Volumes/1A2B-3C4D", rivian: false).displayName == "Drive")
    #expect(info("/Volumes/RIVIAN").displayName == "RIVIAN")
    #expect(info("/Users/daniel/Desktop/Gearguard").displayName == "Gearguard")
}
