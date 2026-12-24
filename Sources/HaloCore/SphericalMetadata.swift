import Foundation

/// Marks an MP4 as a 360° (equirectangular) video so YouTube, Facebook and other 360° players
/// show it as one you can look around in.
///
/// Uses Google's Spherical Video V1 metadata: an XML description in a `uuid` box inside the
/// video track. The file must have its `moov` box last (AVAssetWriter's default), so nothing else
/// in the file moves when the box grows.
public enum SphericalMetadata {
    /// The UUID that identifies Spherical Video V1 metadata.
    static let uuid: [UInt8] = [0xFF, 0xCC, 0x82, 0x63, 0xF8, 0x55, 0x4A, 0x93,
                                0x88, 0x14, 0x58, 0x7A, 0x02, 0x52, 0x1F, 0xDD]

    public struct Failure: LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
    }

    public static func xml(software: String = "Halo") -> String {
        """
        <?xml version="1.0"?><rdf:SphericalVideo xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" \
        xmlns:GSpherical="http://ns.google.com/videos/1.0/spherical/">\
        <GSpherical:Spherical>true</GSpherical:Spherical>\
        <GSpherical:Stitched>true</GSpherical:Stitched>\
        <GSpherical:StitchingSoftware>\(software)</GSpherical:StitchingSoftware>\
        <GSpherical:ProjectionType>equirectangular</GSpherical:ProjectionType>\
        </rdf:SphericalVideo>
        """
    }

    /// Adds the 360° metadata to the video track of the MP4 at `url`, in place.
    public static func inject(into url: URL, software: String = "Halo") throws {
        let fh = try FileHandle(forUpdating: url)
        defer { try? fh.close() }
        let fileSize = try fh.seekToEnd()

        // Find the top-level moov box.
        var offset: UInt64 = 0
        var moov: (offset: UInt64, size: UInt64)?
        while offset + 8 <= fileSize {
            try fh.seek(toOffset: offset)
            guard let h = try fh.read(upToCount: 16).map({ [UInt8]($0) }), h.count >= 8 else { break }
            var size = UInt64(MP4Metadata.be32(h, 0))
            let type = MP4Metadata.be32(h, 4)
            if size == 1, h.count >= 16 { size = MP4Metadata.be64(h, 8) } else if size == 0 { size = fileSize - offset }
            guard size >= 8 else { break }
            if type == MP4Metadata.BoxType.moov { moov = (offset, size) }
            offset += size
        }
        guard let moov else { throw Failure(message: "No movie header found.") }
        guard moov.offset + moov.size == fileSize else {
            throw Failure(message: "The movie header isn't at the end of the file.")
        }
        guard moov.size < 64 * 1024 * 1024 else { throw Failure(message: "Movie header too large.") }
        try fh.seek(toOffset: moov.offset)
        let bytes = [UInt8](try fh.read(upToCount: Int(moov.size)) ?? Data())
        guard bytes.count == Int(moov.size), MP4Metadata.be32(bytes, 0) == UInt32(moov.size) else {
            throw Failure(message: "Unsupported movie header.")
        }

        let newMoov = try rebuiltMoov(bytes, software: software)
        try fh.truncate(atOffset: moov.offset)
        try fh.seek(toOffset: moov.offset)
        try fh.write(contentsOf: Data(newMoov))
    }

    /// The moov box with the spherical uuid box appended to its video trak.
    static func rebuiltMoov(_ moov: [UInt8], software: String) throws -> [UInt8] {
        let children = MP4Metadata.children(moov, 8, moov.count)
        guard let video = children.first(where: { $0.type == BoxType.trak && isVideoTrack(moov, $0.body) }) else {
            throw Failure(message: "No video track found.")
        }
        let xmlBytes = [UInt8](xml(software: software).utf8)
        var uuidBox = be32bytes(UInt32(8 + 16 + xmlBytes.count)) + Array("uuid".utf8) + uuid + xmlBytes
        _ = uuidBox.count

        let trakStart = video.body.lowerBound - 8
        let trakEnd = video.body.upperBound
        guard MP4Metadata.be32(moov, trakStart) == UInt32(trakEnd - trakStart) else {
            throw Failure(message: "Unsupported track header.")
        }
        var trak = Array(moov[trakStart..<trakEnd])
        // Replace any earlier spherical box so the result doesn't depend on how many times this ran.
        trak = removingSphericalBoxes(trak)
        trak += uuidBox
        uuidBox.removeAll()
        trak.replaceSubrange(0..<4, with: be32bytes(UInt32(trak.count)))

        var out = Array(moov[0..<trakStart]) + trak + Array(moov[trakEnd...])
        out.replaceSubrange(0..<4, with: be32bytes(UInt32(out.count)))
        return out
    }

    enum BoxType {
        static let trak: UInt32 = 0x7472_616B   // "trak"
        static let mdia: UInt32 = 0x6D64_6961   // "mdia"
        static let hdlr: UInt32 = 0x6864_6C72   // "hdlr"
        static let vide: UInt32 = 0x7669_6465   // "vide"
        static let uuid: UInt32 = 0x7575_6964   // "uuid"
    }

    static func isVideoTrack(_ b: [UInt8], _ trak: Range<Int>) -> Bool {
        for mdia in MP4Metadata.children(b, trak.lowerBound, trak.upperBound) where mdia.type == BoxType.mdia {
            for hdlr in MP4Metadata.children(b, mdia.body.lowerBound, mdia.body.upperBound) where hdlr.type == BoxType.hdlr {
                // version/flags (4), pre_defined (4), handler_type (4)
                if hdlr.body.count >= 12, MP4Metadata.be32(b, hdlr.body.lowerBound + 8) == BoxType.vide { return true }
            }
        }
        return false
    }

    static func removingSphericalBoxes(_ trak: [UInt8]) -> [UInt8] {
        var out = Array(trak[0..<8])
        for child in MP4Metadata.children(trak, 8, trak.count) {
            let start = child.body.lowerBound - 8
            let isSpherical = child.type == BoxType.uuid && child.body.count >= 16
                && Array(trak[child.body.lowerBound..<(child.body.lowerBound + 16)]) == uuid
            if !isSpherical { out += trak[start..<child.body.upperBound] }
        }
        return out
    }

    static func be32bytes(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }
}
