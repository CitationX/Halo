import Foundation
import HaloRender
import Testing

@Test func bundledProfilesMatchTheCodeDefinedOnes() {
    // The shipped .halocal files are the built-in profiles; they must load to exactly the same values.
    #expect(VehicleProfile.r1s == VehicleProfile.fallbacks[0])
    #expect(VehicleProfile.r1t == VehicleProfile.fallbacks[1])
    #expect(VehicleProfile.r2 == VehicleProfile.fallbacks[2])
    #expect(VehicleProfile.r1s.calibrated && !VehicleProfile.r2.calibrated)
}

@Test func calibrationFileRoundTrips() throws {
    var p = VehicleProfile.r2
    p.cameras[.frontCenter]!.focalAt960 = 470
    p.cameras[.frontCenter]!.cubic = -0.11
    p.cameras[.sideLeft]!.stretch = [1.05, 0.98]
    p.cameras[.sideLeft]!.skew = 0.02
    p.calibrated = true
    let data = try p.calibrationJSON(name: "test", method: "printed markers")
    let back = try VehicleProfile.r2.applying(calibrationJSON: data)
    #expect(back == p)
}

@Test func newerFormatIsRefused() throws {
    let data = try VehicleProfile.r1s.calibrationJSON()
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json["formatVersion"] = VehicleProfile.formatVersion + 1
    let newer = try JSONSerialization.data(withJSONObject: json)
    #expect(throws: (any Error).self) { try VehicleProfile.r1s.applying(calibrationJSON: newer) }
}
