import CoreLocation
import HaloCore
import MapKit
import SwiftUI

/// Street address for a recording's GPS position, from Apple's reverse geocoding (no account or key).
/// Results are remembered for the session; with no network the label simply doesn't appear.
@MainActor
final class AddressLookup {
    static let shared = AddressLookup()
    private var cache: [String: String] = [:]

    private func key(_ c: Coordinate) -> String { String(format: "%.4f,%.4f", c.latitude, c.longitude) }

    func address(for c: Coordinate) async -> String? {
        let k = key(c)
        if let hit = cache[k] { return hit }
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
        if let text, !text.isEmpty { cache[k] = text }
        return text
    }
}

/// "📍 Address" pill shown above the 360° / Top view controls.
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
            }
        }
        .task(id: coordinate) {
            text = nil
            guard let coordinate else { return }
            text = await AddressLookup.shared.address(for: coordinate)
        }
    }
}
