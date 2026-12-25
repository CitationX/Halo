import HaloCore
import HaloRender
import SwiftUI

/// Panel for lining up the 360° seams by hand: pick a camera, nudge its turn / tilt / roll
/// (and the shared lens) while watching the live view behind the panel.
struct CalibrationEditor: View {
    let name: String
    @Binding var draft: VehicleProfile
    /// The profile as it was when editing began, for per-camera reset.
    let original: VehicleProfile
    var onLookAt: (Float) -> Void
    var onCancel: () -> Void
    var onSave: () -> Void

    @State private var camera: CameraPosition = .sideLeft
    @State private var showLens = false
    // Screenshot / test hook (-HaloOpenPicture YES) opens this section.
    @State private var showPicture = UserDefaults.standard.bool(forKey: "HaloOpenPicture")
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    #else
    private let compact = false
    #endif

    private static let cameras: [(CameraPosition, String, Float)] = [
        (.frontCenter, "Front", 0), (.sideRight, "Right", 90), (.rearCenter, "Rear", 180), (.sideLeft, "Left", -90),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Fine-tune alignment").font(.headline)
                    Text(name).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: onSave)
                    .buttonStyle(.borderedProminent).tint(.haloAmber)
                    .keyboardShortcut(.defaultAction)
            }

            Picker("Camera", selection: $camera) {
                ForEach(Self.cameras, id: \.0) { cam, label, _ in Text(label).tag(cam) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: camera) { _, cam in
                if let yaw = Self.cameras.first(where: { $0.0 == cam })?.2 { onLookAt(yaw) }
            }

            angle("Turn", \.yaw, range: -40...40, hint: "Moves this camera's picture left / right")
            angle("Tilt", \.pitch, range: 0...80, hint: "Moves it up / down")
            angle("Roll", \.roll, range: -30...30, hint: "Rotates it")

            DisclosureGroup("Stretch, skew & shift (\(label(camera)))", isExpanded: $showPicture) {
                VStack(spacing: 8) {
                    lensRow("Width", value: poseValue(get: { $0.stretch.x }, set: { $0.stretch.x = $1 }, default: 1),
                            range: 0.80...1.25, step: 0.005, fmt: "%.3f")
                    lensRow("Height", value: poseValue(get: { $0.stretch.y }, set: { $0.stretch.y = $1 }, default: 1),
                            range: 0.80...1.25, step: 0.005, fmt: "%.3f")
                    lensRow("Skew", value: poseValue(get: { $0.skew }, set: { $0.skew = $1 }, default: 0),
                            range: -0.20...0.20, step: 0.005, fmt: "%.3f")
                    // Shift moves the picture; it's stored as the lens centre, which moves the opposite way.
                    lensRow("Shift X", value: poseValue(get: { -$0.principalPoint.x }, set: { $0.principalPoint.x = -$1 }, default: 0),
                            range: -40...40, step: 0.5, fmt: "%.1f")
                    lensRow("Shift Y", value: poseValue(get: { -$0.principalPoint.y }, set: { $0.principalPoint.y = -$1 }, default: 0),
                            range: -40...40, step: 0.5, fmt: "%.1f")
                }
                .padding(.top, 6)
            }
            .font(.callout)

            DisclosureGroup("Lens (all cameras)", isExpanded: $showLens) {
                VStack(spacing: 8) {
                    lensRow("Zoom", value: Binding(get: { Double(draft.focalAt960) }, set: { draft.focalAt960 = Float($0) }),
                            range: 240...420, step: 1, fmt: "%.0f")
                    lensRow("Curve", value: Binding(get: { Double(draft.cubic) }, set: { draft.cubic = Float($0) }),
                            range: -0.06...0.10, step: 0.002, fmt: "%.3f")
                }
                .padding(.top, 6)
            }
            .font(.callout)

            HStack {
                Button("Reset \(label(camera))") { draft.cameras[camera] = original.cameras[camera] }
                    .buttonStyle(.borderless)
                Spacer()
                if !compact {
                    Text("Seams are shown sharp while you edit.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .font(.callout)

            if !compact {
                Text("Tip: look at a seam with lane lines or a curb (the corners of the vehicle) and nudge the side camera's Turn until the lines meet, then Tilt until they're level. Use stretch, skew and shift last: they line up one distance best.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: compact ? nil : 330)
        .frame(maxWidth: compact ? .infinity : nil)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .onAppear { onLookAt(Self.cameras.first { $0.0 == camera }?.2 ?? 0) }
    }

    private func label(_ cam: CameraPosition) -> String {
        Self.cameras.first { $0.0 == cam }?.1 ?? cam.displayName
    }

    private func pose(_ keyPath: WritableKeyPath<VehicleCameraPose, Float>) -> Binding<Double> {
        Binding(
            get: { Double(draft.cameras[camera]?[keyPath: keyPath] ?? 0) },
            set: { draft.cameras[camera]?[keyPath: keyPath] = Float($0) })
    }

    /// A slider with fine −/+ buttons (0.1°), since good alignment comes down to tenths of a degree.
    private func angle(_ title: String, _ keyPath: WritableKeyPath<VehicleCameraPose, Float>,
                       range: ClosedRange<Double>, hint: String) -> some View {
        let value = pose(keyPath)
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout.weight(.medium))
                Spacer()
                Text(String(format: "%.1f°", value.wrappedValue))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(Color.haloAccent)
            }
            HStack(spacing: 8) {
                Button { value.wrappedValue = max(range.lowerBound, value.wrappedValue - 0.1) } label: {
                    Image(systemName: "minus")
                }
                Slider(value: value, in: range)
                Button { value.wrappedValue = min(range.upperBound, value.wrappedValue + 0.1) } label: {
                    Image(systemName: "plus")
                }
            }
            .buttonStyle(.bordered).tint(.haloAmber).foregroundStyle(Color.haloAccent)
            .controlSize(.small)
            .help(hint)
        }
    }

    /// A value of the selected camera's pose, for the stretch / skew / shift rows.
    private func poseValue(get: @escaping (VehicleCameraPose) -> Float,
                           set: @escaping (inout VehicleCameraPose, Float) -> Void, default d: Float) -> Binding<Double> {
        Binding(
            get: { Double(draft.cameras[camera].map(get) ?? d) },
            set: { v in if draft.cameras[camera] != nil { set(&draft.cameras[camera]!, Float(v)) } })
    }

    private func lensRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, fmt: String) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 58, alignment: .leading)
            Button { value.wrappedValue = max(range.lowerBound, value.wrappedValue - step) } label: { Image(systemName: "minus") }
            Slider(value: value, in: range)
            Button { value.wrappedValue = min(range.upperBound, value.wrappedValue + step) } label: { Image(systemName: "plus") }
            // (+ 0 turns -0.0 into 0.0)
            Text(String(format: fmt, value.wrappedValue == 0 ? 0 : value.wrappedValue))
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 54, alignment: .trailing)
        }
        .buttonStyle(.bordered).tint(.haloAmber).foregroundStyle(Color.haloAccent)
        .controlSize(.small)
    }
}
