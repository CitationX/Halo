import Foundation

/// Time formatting for the car's local times, which are stored as if they were GMT.
public enum FloatingTime {
    public static let gmt = TimeZone(secondsFromGMT: 0)!

    public static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = gmt
        return c
    }

    public static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = gmt
        f.dateFormat = format
        return f
    }
}

/// A parsed Rivian file name such as "01_08_26_094745_video_frontCenter.mp4".
public struct ParsedFileName: Equatable, Sendable {
    public var timestampKey: String
    public var floatingDate: Date
    public var camera: CameraPosition
    /// Anything after the camera name, e.g. "t" in "..._sideRight_t.mp4" (seen on Gear Guard event clips).
    public var suffix: String?

    /// Returns nil for anything that is not a Rivian camera file.
    public static func parse(_ fileName: String) -> ParsedFileName? {
        guard fileName.lowercased().hasSuffix(".mp4"), !fileName.hasPrefix(".") else { return nil }
        let stem = String(fileName.dropLast(4))
        var parts = stem.split(separator: "_", omittingEmptySubsequences: false).map(String.init)
        // Two layouts:
        //   MM _ DD _ YY _ HHMMSS _ video _ camera [_ suffix...]      (saved clips, Gear Guard, older drives)
        //   MM _ DD _ YY _ HHMMSS _ camera _ NNN                       (newer DriveStream: part number NNN)
        var part: Int?
        if parts.count >= 6, parts[4].lowercased() != "video", CameraPosition(fileToken: parts[4]) != nil,
           parts[5].count == 3, let n = Int(parts[5]) {
            part = n
            parts = Array(parts[0...3]) + ["video", parts[4]] + Array(parts[6...])
        }
        guard parts.count >= 6, parts[4].lowercased() == "video",
              parts[0].count == 2, parts[1].count == 2, parts[2].count == 2, parts[3].count == 6,
              let month = Int(parts[0]), let day = Int(parts[1]), let yy = Int(parts[2]),
              let hms = Int(parts[3]),
              let camera = CameraPosition(fileToken: parts[5])
        else { return nil }

        var dc = DateComponents()
        dc.year = 2000 + yy
        dc.month = month
        dc.day = day
        dc.hour = hms / 10000
        dc.minute = (hms / 100) % 100
        dc.second = hms % 100
        guard (1...12).contains(month), (1...31).contains(day),
              dc.hour! < 24, dc.minute! < 60, dc.second! < 60,
              let date = FloatingTime.calendar.date(from: dc)
        else { return nil }

        let suffix = parts.count > 6 ? parts[6...].joined(separator: "_") : nil
        var key = parts[0...3].joined(separator: "_")
        var start = date
        if let part {
            // Parts of one drive share the folder's start time: keep them apart and in order.
            key += String(format: "_%03d", part)
            start = date.addingTimeInterval(Double(part - 1) * 0.001)
        }
        return ParsedFileName(timestampKey: key, floatingDate: start, camera: camera, suffix: suffix)
    }
}

/// Parses ISO 6709 location strings, e.g. "+37.4119-121.9564/" or "+37.4119-121.9564+012.000/".
public enum ISO6709 {
    public static func parse(_ text: String) -> Coordinate? {
        var numbers: [String] = []
        var current = ""
        for ch in text.trimmingCharacters(in: .whitespacesAndNewlines) {
            if ch == "/" { break }
            if ch == "+" || ch == "-" {
                if !current.isEmpty { numbers.append(current) }
                current = String(ch)
            } else if ch.isNumber || ch == "." {
                guard !current.isEmpty else { return nil }   // must start with a sign
                current.append(ch)
            } else {
                // Not plain decimal degrees (e.g. a "CRS" suffix). Stop here.
                break
            }
        }
        if !current.isEmpty { numbers.append(current) }
        guard numbers.count >= 2,
              let lat = Double(numbers[0]), let lon = Double(numbers[1]),
              (-90...90).contains(lat), (-180...180).contains(lon)
        else { return nil }
        // 0,0 means the car had no GPS fix.
        if lat == 0 && lon == 0 { return nil }
        let alt = numbers.count >= 3 ? Double(numbers[2]) : nil
        return Coordinate(latitude: lat, longitude: lon, altitude: alt)
    }
}

/// Parses riv_video_data.txt, e.g. "rivian signature2025-05-31 : 16:41:53".
public enum DriveSignature {
    public static func parseDate(_ text: String) -> Date? {
        let digits = text.replacingOccurrences(of: " ", with: "")
        guard let range = digits.range(of: #"\d{4}-\d{2}-\d{2}:\d{2}:\d{2}:\d{2}"#, options: .regularExpression)
        else { return nil }
        return FloatingTime.formatter("yyyy-MM-dd:HH:mm:ss").date(from: String(digits[range]))
    }
}
