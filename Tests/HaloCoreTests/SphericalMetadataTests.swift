import Foundation
import Testing
@testable import HaloCore

private func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
    SphericalMetadata.be32bytes(UInt32(8 + body.count)) + Array(type.utf8) + body
}

/// [ftyp][mdat][moov[mvhd][trak[tkhd][mdia[hdlr vide]]][trak[mdia[hdlr soun]]]]
private func tinyMP4() -> [UInt8] {
    let ftyp = box("ftyp", Array("isom".utf8) + [0, 0, 0, 1] + Array("isommp42".utf8))
    let mdat = box("mdat", [UInt8](repeating: 0xAB, count: 64))
    // mvhd v0: version/flags, creation, modification, timescale=600, duration=1200, then padding
    let mvhd = box("mvhd", [0, 0, 0, 0] + [0, 0, 0, 0] + [0, 0, 0, 0] + [0, 0, 2, 0x58] + [0, 0, 4, 0xB0] + [UInt8](repeating: 0, count: 80))
    func hdlr(_ kind: String) -> [UInt8] { box("hdlr", [0, 0, 0, 0] + [0, 0, 0, 0] + Array(kind.utf8) + [UInt8](repeating: 0, count: 13)) }
    let videoTrak = box("trak", box("tkhd", [UInt8](repeating: 0, count: 84)) + box("mdia", hdlr("vide")))
    let soundTrak = box("trak", box("mdia", hdlr("soun")))
    let moov = box("moov", mvhd + soundTrak + videoTrak)
    return ftyp + mdat + moov
}

@Test func injectsSphericalMetadataIntoVideoTrack() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sph-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    let original = tinyMP4()
    try Data(original).write(to: url)

    try SphericalMetadata.inject(into: url)
    try SphericalMetadata.inject(into: url)   // running twice must not add a second box

    let out = [UInt8](try Data(contentsOf: url))
    // Everything before moov (ftyp, mdat) is untouched.
    let moovStart = original.count - Int(MP4Metadata.be32(original, original.count - (original.count - 0)))
    _ = moovStart
    let topLevel = MP4Metadata.children(out, 0, out.count)
    #expect(topLevel.map(\.type) == [0x6674_7970, 0x6D64_6174, MP4Metadata.BoxType.moov])
    #expect(Array(out[0..<(topLevel[2].body.lowerBound - 8)]) == Array(original[0..<(topLevel[2].body.lowerBound - 8)]))

    // Sizes add up all the way down, and the uuid box sits in the video trak only, once.
    let moov = topLevel[2]
    let traks = MP4Metadata.children(out, moov.body.lowerBound, moov.body.upperBound).filter { $0.type == SphericalMetadata.BoxType.trak }
    #expect(traks.count == 2)
    func uuidCount(_ t: (type: UInt32, body: Range<Int>)) -> Int {
        MP4Metadata.children(out, t.body.lowerBound, t.body.upperBound).filter { $0.type == SphericalMetadata.BoxType.uuid }.count
    }
    let video = try #require(traks.first { SphericalMetadata.isVideoTrack(out, $0.body) })
    let sound = try #require(traks.first { !SphericalMetadata.isVideoTrack(out, $0.body) })
    #expect(uuidCount(video) == 1)
    #expect(uuidCount(sound) == 0)
    #expect(String(decoding: out, as: UTF8.self).contains("<GSpherical:ProjectionType>equirectangular</GSpherical:ProjectionType>"))

    // The movie header still parses.
    let info = MP4Metadata.parseMoov(Array(out[moov.body]))
    #expect(info.duration == 2)
}
