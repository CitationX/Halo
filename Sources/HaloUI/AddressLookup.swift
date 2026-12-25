import CoreLocation
import HaloCore
import MapKit
import SwiftUI

/// Street address for a recording's GPS position, from Apple's reverse geocoding (no account or key).
/// Results are remembered for the session; with no network the label simply doesn't appear.
@MainActor
final class AddressLookup {
    static let shared = AddressLookup()
    /// Saved between launches so each place is looked up only once.
    private var cache: [String: String]
    private var tail: Task<Void, Never>?
    private let file: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("HaloAddresses.json")
    }()

    private init() {
        cache = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))) ?? [:]
    }

    private func key(_ c: Coordinate) -> String { String(format: "%.4f,%.4f", c.latitude, c.longitude) }

    func address(for c: Coordinate) async -> String? {
        let k = key(c)
        if let hit = cache[k] { return hit }
        // One lookup at a time: Apple limits how quickly an app may ask, and a list asks for many.
        let previous = tail
        let job = Task { () -> String? in
            await previous?.value
            if let hit = self.cache[k] { return hit }
            let text = await self.lookup(c)
            if let text, !text.isEmpty {
                self.cache[k] = text
                try? JSONEncoder().encode(self.cache).write(to: self.file, options: .atomic)
            }
            try? await Task.sleep(for: .milliseconds(300))
            return text
        }
        tail = Task { _ = await job.value }
        return await job.value
    }

    private func lookup(_ c: Coordinate) async -> String? {
        let location = CLLocation(latitude: c.latitude, longitude: c.longitude)
        var text: String?
        if #available(iOS 26, macOS 26, *) {
            if let request = MKReverseGeocodingRequest(location: location),
               let item = try? await request.mapItems.first {
                text = item.address?.shortAddress ?? item.name
            }
        } else {
            if let p = try? await CLGeocoder().reverseGeocodeLocation(location).first {
                let street = p.thoroughfare.map { t in p.subThoroughfare.map { "\($0) \(t)" } ?? t } ?? p.name
                text = [street, p.locality, p.administrativeArea].compactMap { $0 }.joined(separator: ", ")
            }
        }
        return text
    }
}

/// "📍 Address" pill shown above the 360° view controls and in the Cameras view.
struct AddressLabel: View {
    let coordinate: Coordinate?
    @State private var text: String?

    var body: some View {
        Group {
            if let text {
                Label(text, systemImage: "mappin.and.ellipse")
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule())
                    .accessibilityLabel("Recorded near \(text)")
            } else {
                // Something must be here: SwiftUI doesn't start .task on an empty view.
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .animation(.easeOut(duration: 0.25), value: text)   // fades in when the address arrives
        .task(id: coordinate) {
            text = nil
            guard let coordinate else { return }
            text = await AddressLookup.shared.address(for: coordinate)
        }
    }
}
