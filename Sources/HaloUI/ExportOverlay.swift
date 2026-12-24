import CoreImage
import Foundation
import HaloCore

/// Draws the bar at the bottom of exported videos (date, running clock, clip type, location, "Halo")
/// with CoreImage. Text images are cached, since the clock only changes once a second.
final class ExportOverlay {
    private var cache: [String: CIImage] = [:]
    private static let clock = FloatingTime.formatter("EEE, MMM d, yyyy  ·  h:mm:ss a")

    static let amber = CIColor(red: 0.961, green: 0.651, blue: 0.137)

    /// The bar along the bottom of a `size` frame (CoreImage coordinates: origin bottom-left).
    func bar(size: CGSize, height: CGFloat, now: Date, subtitle: String, translucent: Bool = false) -> CIImage {
        let bg = CIColor(red: 0.10, green: 0.12, blue: 0.15, alpha: translucent ? 0.82 : 1)
        var image = CIImage(color: bg).cropped(to: CGRect(x: 0, y: 0, width: size.width, height: height))
        image = CIImage(color: Self.amber).cropped(to: CGRect(x: 0, y: height - 3, width: size.width, height: 3))
            .composited(over: image)
        let scale = max(1, size.width / 1920)
        if let clock = text(Self.clock.string(from: now), size: 26 * scale, font: "HelveticaNeue-Bold") {
            image = clock.transformed(by: CGAffineTransform(translationX: 20 * scale, y: (height - clock.extent.height) / 2))
                .composited(over: image)
            if let sub = text(subtitle, size: 20 * scale, font: "HelveticaNeue") {
                image = sub.transformed(by: CGAffineTransform(translationX: 20 * scale + clock.extent.width + 36 * scale,
                                                              y: (height - sub.extent.height) / 2))
                    .composited(over: image)
            }
        }
        if let mark = text("Halo", size: 24 * scale, font: "HelveticaNeue-Bold", color: Self.amber) {
            image = mark.transformed(by: CGAffineTransform(translationX: size.width - mark.extent.width - 20 * scale,
                                                           y: (height - mark.extent.height) / 2))
                .composited(over: image)
        }
        return image
    }

    /// Text as an image (white unless `color` is given), origin at 0,0.
    func text(_ string: String, size: CGFloat, font: String, color: CIColor = CIColor(red: 1, green: 1, blue: 1)) -> CIImage? {
        let key = "\(string)|\(size)|\(font)|\(color.stringRepresentation)"
        if let hit = cache[key] { return hit }
        guard let filter = CIFilter(name: "CITextImageGenerator") else { return nil }
        filter.setValue(string, forKey: "inputText")
        filter.setValue(font, forKey: "inputFontName")
        filter.setValue(size, forKey: "inputFontSize")
        filter.setValue(1.0, forKey: "inputScaleFactor")
        guard var img = filter.outputImage else { return nil }
        // The generator draws black text on clear; tint it.
        img = CIImage(color: color).cropped(to: img.extent)
            .applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: img])
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        if cache.count > 200 { cache.removeAll() }
        cache[key] = img
        return img
    }

    /// The subtitle shown after the clock: clip type, GPS point, time zone.
    static func subtitle(for recording: Recording, metadata: RecordingMetadata?) -> String {
        var parts = [recording.category.displayName]
        if let loc = metadata?.location { parts.append(String(format: "%.5f, %.5f", loc.latitude, loc.longitude)) }
        if let tz = Format.utcOffset(metadata?.utcOffsetSeconds) { parts.append(tz) }
        return parts.joined(separator: "   ·   ")
    }
}
