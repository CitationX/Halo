import Foundation

/// Reads the few things we need from an MP4's header without decoding any video:
/// duration, UTC creation time (mvhd) and the GPS point (udta/©xyz).
/// It only reads the moov box, so it is fast even on large files.
public enum MP4Metadata {
    public struct Info: Equatable, Sendable {
        public var duration: Double?
        public var creationDate: Date?
        public var location: Coordinate?
        public var rawLocation: String?
    }

    enum BoxType {
        static let moov: UInt32 = 0x6D6F_6F76  // "moov"
        static let mvhd: UInt32 = 0x6D76_6864  // "mvhd"
        static let udta: UInt32 = 0x7564_7461  // "udta"
        static let xyz: UInt32 = 0xA978_797A   // "©xyz"
    }

    /// Seconds between 1904-01-01 (MP4 epoch) and 1970-01-01.
    static let mp4EpochOffset: Double = 2_082_844_800

    public static func read(url: URL) throws -> Info {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let fileSize = try fh.seekToEnd()

        var offset: UInt64 = 0
        while offset + 8 <= fileSize {
            try fh.seek(toOffset: offset)
            guard let header = try fh.read(upToCount: 16), header.count >= 8 else { break }
            let h = [UInt8](header)
            var size = UInt64(be32(h, 0))
            let type = be32(h, 4)
            var headerLen: UInt64 = 8
            if size == 1 {
                guard h.count >= 16 else { break }
                size = be64(h, 8)
                headerLen = 16
            } else if size == 0 {
                size = fileSize - offset
            }
            guard size >= headerLen, offset + size <= fileSize else { break }

            if type == BoxType.moov {
                guard size < 64 * 1024 * 1024 else { break }
                try fh.seek(toOffset: offset + headerLen)
                let body = try fh.read(upToCount: Int(size - headerLen)) ?? Data()
                return parseMoov([UInt8](body))
            }
            offset += size
        }
        return Info()
    }

    static func parseMoov(_ b: [UInt8]) -> Info {
        var info = Info()
        for box in children(b, 0, b.count) {
            switch box.type {
            case BoxType.mvhd:
                let p = box.body.lowerBound
                guard box.body.count >= 20 else { continue }
                let version = b[p]
                var creation: UInt64 = 0, timescale: UInt32 = 0, duration: UInt64 = 0
                if version == 1, box.body.count >= 32 {
                    creation = be64(b, p + 4)
                    timescale = be32(b, p + 20)
                    duration = be64(b, p + 24)
                } else {
                    creation = UInt64(be32(b, p + 4))
                    timescale = be32(b, p + 12)
                    duration = UInt64(be32(b, p + 16))
                }
                if timescale > 0 { info.duration = Double(duration) / Double(timescale) }
                if creation > 0 { info.creationDate = Date(timeIntervalSince1970: Double(creation) - mp4EpochOffset) }
            case BoxType.udta:
                for child in children(b, box.body.lowerBound, box.body.upperBound) where child.type == BoxType.xyz {
                    // 2-byte string length, 2-byte language code, then the text.
                    let p = child.body.lowerBound
                    guard child.body.count >= 4 else { continue }
                    let len = Int(be16(b, p))
                    let start = p + 4
                    let end = min(start + len, child.body.upperBound)
                    let text = String(decoding: b[start..<end], as: UTF8.self)
                    info.rawLocation = text
                    info.location = ISO6709.parse(text)
                }
            default:
                break
            }
        }
        return info
    }

    static func children(_ b: [UInt8], _ start: Int, _ end: Int) -> [(type: UInt32, body: Range<Int>)] {
        var out: [(UInt32, Range<Int>)] = []
        var p = start
        while p + 8 <= end {
            var size = Int(be32(b, p))
            let type = be32(b, p + 4)
            var headerLen = 8
            if size == 1 {
                guard p + 16 <= end else { break }
                size = Int(be64(b, p + 8))
                headerLen = 16
            } else if size == 0 {
                size = end - p
            }
            guard size >= headerLen, p + size <= end else { break }
            out.append((type, (p + headerLen)..<(p + size)))
            p += size
        }
        return out
    }

    static func be16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) << 8 | UInt16(b[i + 1]) }
    static func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
    static func be64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(be32(b, i)) << 32 | UInt64(be32(b, i + 4)) }
}
