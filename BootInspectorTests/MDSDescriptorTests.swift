import CryptoKit
import Foundation
import Testing
@testable import BootInspector

struct MDSDescriptorTests {
    @Test func readsMixedSectorSizesUsingDescriptorOffsets() throws {
        try withFixture { cue, mdf, descriptor in
            try descriptor.write(to: cue)
            let result = try PlayStationInspector.inspect(cue)
            #expect(result.saturn?.productCode == "T-9527G")
            #expect(result.tracks.map(\.type) == ["MODE1/2048", "AUDIO"])
            #expect(result.tracks.map(\.frames) == [1, 1])
            #expect(result.tracks.map(\.byteOffset) == [17, 2065])
            #expect(result.tracks.map(\.pregap) == [150, 0])
            #expect(result.tracks.allSatisfy { $0.file == mdf })
            let source = try Data(contentsOf: mdf)
            let dataHash = Insecure.SHA1.hash(data: source[17..<2065]).map { String(format: "%02x", $0) }.joined()
            let audioHash = Insecure.SHA1.hash(data: source[2065..<4417]).map { String(format: "%02x", $0) }.joined()
            #expect(try PlayStationInspector.trackHashes(result) == [1: dataHash, 2: audioHash])
        }
    }

    @Test func rejectsTruncatedExtentAndDescriptor() throws {
        try withFixture { cue, mdf, descriptor in
            try descriptor.write(to: cue)
            try Data(count: 2065).write(to: mdf)
            let result = try PlayStationInspector.inspect(cue)
            #expect(result.tracks[1].frames == nil)
            #expect(result.warnings.contains(where: { $0.contains("truncated sector boundaries") }))
            try descriptor.prefix(0x70).write(to: cue)
            #expect(throws: PlayStationInspector.InspectionError.self) {
                try PlayStationInspector.inspect(cue)
            }
        }
    }

    private func withFixture(_ run: (URL, URL, Data) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mds = dir.appendingPathComponent("Disc.mds")
        let mdf = dir.appendingPathComponent("Disc.mdf")

        var data = Data(count: 0x138)
        func put(_ offset: Int, _ width: Int, _ value: Int) {
            for i in 0..<width { data[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
        }
        data.replaceSubrange(0..<16, with: "MEDIA DESCRIPTOR".utf8)
        put(0x10, 1, 1)
        put(0x14, 2, 1)
        put(0x50, 4, 0x58)
        put(0x62, 1, 2)
        put(0x64, 2, 1)
        put(0x66, 2, 2)
        put(0x6C, 4, 0x70)
        put(0x70, 1, 0xAA)
        put(0x74, 1, 1)
        put(0x7C, 4, 0x110)
        put(0x80, 2, 2048)
        put(0x98, 8, 17)
        put(0xA0, 4, 1)
        put(0xA4, 4, 0x120)
        put(0xC0, 1, 0xA9)
        put(0xC4, 1, 2)
        put(0xCC, 4, 0x118)
        put(0xD0, 2, 2352)
        put(0xE4, 4, 1)
        put(0xE8, 8, 2065)
        put(0xF0, 4, 1)
        put(0xF4, 4, 0x120)
        put(0x110, 4, 150)
        put(0x114, 4, 1)
        put(0x11C, 4, 1)
        put(0x120, 4, 0x130)
        data.replaceSubrange(0x130..<0x135, with: "*.mdf".utf8)

        var disc = Data(count: 2065 + 2352)
        disc.replaceSubrange(17..<33, with: "SEGA SEGASATURN ".utf8)
        disc.replaceSubrange(49..<59, with: "T-9527G   ".utf8)
        disc[81] = 0x4A
        try disc.write(to: mdf)
        try run(mds, mdf, data)
    }
}
