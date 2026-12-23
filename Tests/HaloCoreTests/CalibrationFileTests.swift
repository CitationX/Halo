import Foundation
import Testing
@testable import HaloCore
@testable import HaloRender

@Test func loadsMarkerCalibrationFile() throws {
    // Shape written by Scripts/marker_calibrate.py (full-resolution pixels).
    let json = """
    {
      "imageWidth": 1920, "imageHeight": 1536,
      "focalPixels": 663.2, "cubic": 0.022,
      "cameras": {
        "frontCenter": {"yaw": 1.5, "pitch": 40.0, "roll": -0.5, "position": [0.0, 0.7, 2.51], "principalPoint": [4.0, -6.0]},
        "rearCenter":  {"yaw": -6.0, "pitch": 34.0, "roll": -3.0, "position": [0.0, 1.0, -2.52]},
        "sideLeft":    {"yaw": -5.0, "pitch": 41.0, "roll": -7.0, "position": [-1.1, 1.12, 0.95]},
        "sideRight":   {"yaw": 16.0, "pitch": 45.0, "roll": 9.0, "position": [1.1, 1.12, 0.95]}
      },
      "profile": "R1S", "method": "printed markers"
    }
    """
    let p = try VehicleProfile.r1t.applying(calibrationJSON: Data(json.utf8))
    #expect(p.id == "R1T")                       // keeps the vehicle it was applied to
    #expect(p.calibrated)
    #expect(abs(p.focalAt960 - 331.6) < 0.01)    // 663.2 px at 1920 wide = 331.6 at 960
    let front = try #require(p.cameras[.frontCenter])
    #expect(front.yaw == 1.5 && front.pitch == 40.0)
    #expect(front.principalPoint == SIMD2<Float>(2.0, -3.0))
    #expect(p.cameras[.rearCenter]?.principalPoint == .zero)
}

@Test func rejectsOtherJSON() {
    #expect(throws: (any Error).self) {
        _ = try VehicleProfile.r1s.applying(calibrationJSON: Data("{\"hello\": 1}".utf8))
    }
}

@Test func profileRoundTripsThroughCalibrationFile() throws {
    var edited = VehicleProfile.r1s
    edited.cameras[.sideLeft]?.yaw += 1.3
    edited.cameras[.sideLeft]?.principalPoint = SIMD2(1.5, -2)
    edited.focalAt960 = 330
    let data = try edited.calibrationJSON(name: "My R1S")
    let back = try VehicleProfile.r1s.applying(calibrationJSON: data)
    #expect(back.focalAt960 == 330)
    #expect(back.cubic == edited.cubic)
    for cam in [CameraPosition.frontCenter, .rearCenter, .sideLeft, .sideRight] {
        #expect(back.cameras[cam] == edited.cameras[cam])
    }
    #expect(back.bodyMin == edited.bodyMin && back.bodyMax == edited.bodyMax)
}
