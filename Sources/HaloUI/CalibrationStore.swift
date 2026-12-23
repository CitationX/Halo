import Foundation
import HaloRender

/// Keeps a calibration.json from the printed-marker kit for each vehicle model, and applies it.
enum CalibrationStore {
    private static func key(_ vehicleID: String) -> String { "surround.customCalibration.\(vehicleID)" }

    static func hasCustom(_ vehicleID: String) -> Bool {
        UserDefaults.standard.data(forKey: key(vehicleID)) != nil
    }

    /// The built-in profile, with the user's calibration on top if they loaded one.
    static func profile(for vehicleID: String) -> VehicleProfile {
        let base = VehicleProfile.named(vehicleID)
        guard let data = UserDefaults.standard.data(forKey: key(vehicleID)),
              let custom = try? base.applying(calibrationJSON: data) else { return base }
        return custom
    }

    /// Reads and checks a calibration file. Returns a message for the user.
    static func importFile(_ url: URL, for vehicleID: String) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            _ = try VehicleProfile.named(vehicleID).applying(calibrationJSON: data)   // validate
            UserDefaults.standard.set(data, forKey: key(vehicleID))
            return "Loaded \(url.lastPathComponent) for the \(vehicleID)."
        } catch {
            return "That file isn't a Halo calibration: \(error.localizedDescription)"
        }
    }

    static func remove(for vehicleID: String) {
        UserDefaults.standard.removeObject(forKey: key(vehicleID))
    }
}
