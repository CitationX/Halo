import Foundation
import HaloRender
import SwiftUI
import UniformTypeIdentifiers

/// A calibration the user made: from the marker kit, an imported file, or fine-tuned by hand.
struct CalibrationProfile: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    /// Which built-in vehicle this starts from (R1S, R1T, R2).
    var vehicleID: String
    /// Where it came from, shown under the name.
    var source: String
    var modified: Date
    /// calibration.json contents (same format as the marker kit writes).
    var calibration: Data

    var profile: VehicleProfile? { try? VehicleProfile.named(vehicleID).applying(calibrationJSON: calibration) }
}

/// The user's calibration profiles and which profile the 360° view uses.
@MainActor
final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()

    @Published private(set) var custom: [CalibrationProfile] = []
    /// True while the fine-tune panel is open (the player gives the 360° view more room).
    @Published var isFineTuning = false
    /// "builtin:R1S" for a built-in profile, or a custom profile's UUID string.
    @Published var activeID: String {
        didSet { UserDefaults.standard.set(activeID, forKey: Self.activeKey) }
    }

    private static let profilesKey = "calibration.profiles"
    private static let activeKey = "calibration.active"

    private init() {
        let d = UserDefaults.standard
        activeID = d.string(forKey: Self.activeKey) ?? "builtin:" + (d.string(forKey: "surround.vehicle") ?? VehicleProfile.r1s.id)
        if let data = d.data(forKey: Self.profilesKey),
           let list = try? JSONDecoder().decode([CalibrationProfile].self, from: data) {
            custom = list
        }
        migrateOldFiles()
    }

    // MARK: Reading

    static func builtinID(_ vehicleID: String) -> String { "builtin:" + vehicleID }

    var activeCustom: CalibrationProfile? { custom.first { $0.id.uuidString == activeID } }

    var activeProfile: VehicleProfile {
        if let c = activeCustom, let p = c.profile { return p }
        if activeID.hasPrefix("builtin:") { return VehicleProfile.named(String(activeID.dropFirst(8))) }
        return .r1s
    }

    var activeName: String { activeCustom?.name ?? activeProfile.name }

    // MARK: Changing

    /// Makes an editable copy of the active profile and switches to it.
    @discardableResult
    func duplicateActive(named name: String? = nil) -> CalibrationProfile? {
        let base = activeProfile
        guard let data = try? base.calibrationJSON(name: name) else { return nil }
        let new = CalibrationProfile(id: UUID(), name: name ?? uniqueName("My \(base.id)"), vehicleID: base.id,
                                     source: "Copy of \(activeName)", modified: Date(), calibration: data)
        custom.append(new)
        save()
        activeID = new.id.uuidString
        return new
    }

    /// Imports a calibration.json as a new profile and switches to it. Returns a message for the user.
    func importFile(_ url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            struct Head: Decodable { var profile: String?; var name: String?; var method: String? }
            let head = try? JSONDecoder().decode(Head.self, from: data)
            let vehicle = VehicleProfile.all.first { $0.id == head?.profile }?.id ?? activeProfile.id
            _ = try VehicleProfile.named(vehicle).applying(calibrationJSON: data)   // validate
            let name = uniqueName(head?.name ?? "My \(vehicle)")
            let new = CalibrationProfile(id: UUID(), name: name, vehicleID: vehicle,
                                         source: head?.method == "printed markers" ? "Marker kit" : "Imported \(url.lastPathComponent)",
                                         modified: Date(), calibration: data)
            custom.append(new)
            save()
            activeID = new.id.uuidString
            return "Added “\(name)” and switched to it."
        } catch {
            return "That file isn't a Halo calibration: \(error.localizedDescription)"
        }
    }

    /// Saves a solved profile (e.g. from the marker calibration) as a new profile and switches to it.
    @discardableResult
    func add(_ profile: VehicleProfile, name: String, source: String) -> CalibrationProfile? {
        let name = uniqueName(name)
        guard let data = try? profile.calibrationJSON(name: name, method: source) else { return nil }
        let new = CalibrationProfile(id: UUID(), name: name, vehicleID: profile.id, source: source,
                                     modified: Date(), calibration: data)
        custom.append(new)
        save()
        activeID = new.id.uuidString
        return new
    }

    func update(_ id: UUID, with profile: VehicleProfile) {
        guard let i = custom.firstIndex(where: { $0.id == id }),
              let data = try? profile.calibrationJSON(name: custom[i].name) else { return }
        custom[i].calibration = data
        custom[i].modified = Date()
        if !custom[i].source.hasSuffix("fine-tuned") { custom[i].source += ", fine-tuned" }
        save()
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = custom.firstIndex(where: { $0.id == id }) else { return }
        custom[i].name = trimmed
        save()
    }

    func delete(_ id: UUID) {
        let wasActive = activeCustom?.id == id
        let vehicle = custom.first { $0.id == id }?.vehicleID ?? VehicleProfile.r1s.id
        custom.removeAll { $0.id == id }
        save()
        if wasActive { activeID = Self.builtinID(vehicle) }
    }

    func exportData(_ id: UUID) -> Data? {
        guard let c = custom.first(where: { $0.id == id }), let p = c.profile else { return nil }
        return try? p.calibrationJSON(name: c.name, method: c.source)
    }

    // MARK: Storage

    private func save() {
        if let data = try? JSONEncoder().encode(custom) {
            UserDefaults.standard.set(data, forKey: Self.profilesKey)
        }
    }

    private func uniqueName(_ base: String) -> String {
        var name = base, n = 2
        while custom.contains(where: { $0.name == name }) { name = "\(base) \(n)"; n += 1 }
        return name
    }

    /// Earlier builds kept one loaded file per vehicle; turn those into profiles.
    private func migrateOldFiles() {
        let d = UserDefaults.standard
        for v in VehicleProfile.all {
            let key = "surround.customCalibration.\(v.id)"
            guard let data = d.data(forKey: key) else { continue }
            if (try? v.applying(calibrationJSON: data)) != nil {
                let p = CalibrationProfile(id: UUID(), name: uniqueName("My \(v.id)"), vehicleID: v.id,
                                           source: "Loaded file", modified: Date(), calibration: data)
                custom.append(p)
                if activeID == Self.builtinID(v.id) { activeID = p.id.uuidString }
            }
            d.removeObject(forKey: key)
        }
        save()
    }
}

public extension UTType {
    /// A Halo calibration (.halocal): plain JSON, the same as the built-in profiles and calibration.json.
    static let haloCalibration = UTType(exportedAs: "com.onbitapps.halo.calibration", conformingTo: .json)
}

/// Lets a calibration be saved with the system "Export" panel.
struct CalibrationDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.haloCalibration, .json] }
    static var writableContentTypes: [UTType] { [.haloCalibration] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
