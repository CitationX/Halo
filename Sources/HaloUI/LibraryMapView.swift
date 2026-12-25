import HaloCore
import MapKit
import SwiftUI

/// Every recording that has a GPS point, as a pin. Click a pin to see the clip, then play it.
struct LibraryMapView: View {
    @EnvironmentObject private var library: LibraryStore
    let recordings: [Recording]
    @Binding var selection: Recording.ID?
    var onPlay: () -> Void

    @State private var mapSelection: Recording.ID?
    @State private var position: MapCameraPosition = .automatic

    private struct Pin: Identifiable {
        var id: Recording.ID { recording.id }
        var recording: Recording
        var coordinate: Coordinate
        var route: [Coordinate]
    }

    private var pins: [Pin] {
        recordings.compactMap { rec in
            guard let meta = library.metadata[rec.id], let loc = meta.location else { return nil }
            return Pin(recording: rec, coordinate: loc, route: meta.route)
        }
    }

    var body: some View {
        let pins = self.pins
        Map(position: $position, selection: $mapSelection) {
            ForEach(pins) { pin in
                if pin.route.count > 1 {
                    MapPolyline(coordinates: pin.route.map(\.clLocation))
                        .stroke(pin.recording.category.color.opacity(0.8), lineWidth: 3)
                }
                Marker(Format.dayAndTime(pin.recording.floatingStart),
                       systemImage: pin.recording.category.symbolName,
                       coordinate: pin.coordinate.clLocation)
                    .tint(pin.recording.category.color)
                    .tag(pin.recording.id)
            }
        }
        .mapControls {
            #if os(macOS)
            MapZoomStepper()
            #endif
            MapCompass()
            MapScaleView()
        }
        .overlay(alignment: .top) {
            if let id = mapSelection, let rec = recordings.first(where: { $0.id == id }) {
                SelectedClipCard(recording: rec, metadata: library.metadata[rec.id]) {
                    selection = rec.id
                    onPlay()
                }
                .padding(12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomLeading) {
            Text(library.isScanning ? "Reading locations…" : "\(pins.count) of \(recordings.count) recordings have a location")
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
                .padding(12)
        }
        .animation(.snappy(duration: 0.2), value: mapSelection)
        .onAppear { mapSelection = selection }
    }
}

private struct SelectedClipCard: View {
    let recording: Recording
    let metadata: RecordingMetadata?
    var play: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ThumbnailImage(kind: .frame, recording: recording, location: nil,
                           placeholderSymbol: recording.category.symbolName)
                .frame(width: 90, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Label(recording.category.displayName, systemImage: recording.category.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(recording.category.color)
                Text(Format.full(recording.floatingStart)).font(.headline)
                Text([metadata.map { Format.duration($0.totalDuration) },
                      recording.cameras.count == 1 ? recording.cameras[0].displayName + " cam" : "\(recording.cameras.count) cameras"]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(action: play) { Label("Play", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent).tint(.haloAmber)
                .keyboardShortcut(.defaultAction)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 6, y: 2)
    }
}
