import Foundation
import Testing
import zlib
@testable import BootInspector

struct PBPDiscTests {
    @Test func readsRawAndDeflatedSectors() throws {
        for compress in [false, true] {
            try withFixture(compress: compress) { image in
                let disc = try PBPDisc(image)
                let report = try PlayStationInspector.inspect(image)
                #expect(report.tracks.map(\.type) == ["MODE1/2352"])
                #expect(report.tracks[0].frames == 16)
                #expect(report.tracks[0].pregap == 150)
                #expect(try disc.sector(track: report.tracks[0], block: 1).first == 0x5A)
                #expect(throws: PlayStationInspector.InspectionError.self) {
                    try disc.sector(track: report.tracks[0], block: 16)
                }
            }
        }
    }

    @Test func rejectsEncryptedAndTruncatedImages() throws {
        try withFixture(compress: true) { image in
            var data = try Data(contentsOf: image)
            data.replaceSubrange(0x428..<0x42C, with: [0, 0x50, 0x47, 0x44])
            try data.write(to: image)
            #expect(throws: PlayStationInspector.InspectionError.self) { try PBPDisc(image) }
            try data.prefix(0x28).write(to: image)
            #expect(throws: PlayStationInspector.InspectionError.self) { try PBPDisc(image) }
        }
    }

    private func withFixture(compress: Bool, _ run: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension("pbp")
        defer { try? FileManager.default.removeItem(at: url) }
        let psar = 0x28
        let toc = psar + 0x800
        var data = Data(count: psar + 0x4020)
        func put(_ offset: Int, _ width: Int, _ value: Int) {
            for i in 0..<width { data[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
        }
        data.replaceSubrange(0..<4, with: [0, 0x50, 0x42, 0x50])
        put(0x24, 4, psar)
        data.replaceSubrange(psar..<(psar + 12), with: "PSISOIMG0000".utf8)
        data[toc + 2] = 0xA0
        data[toc + 7] = 1
        data[toc + 12] = 0xA1
        data[toc + 17] = 1
        data[toc + 22] = 0xA2
        data[toc + 29] = 0x16
        data[toc + 30] = 0x41
        data[toc + 32] = 1
        data[toc + 38] = 2
        put(psar + 0xBFC, 4, 0x4020)

        var block = Data(count: 16 * 2352)
        block[15] = 1
        block[2352 + 16] = 0x5A
        if compress {
            var stream = z_stream()
            guard deflateInit2_(&stream, 6, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                                ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw PlayStationInspector.InspectionError("Fixture deflate initialization failed.")
            }
            defer { deflateEnd(&stream) }
            var encoded = Data(count: block.count)
            let result = encoded.withUnsafeMutableBytes { out in
                block.withUnsafeBytes { input in
                    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                    stream.avail_in = uInt(input.count)
                    stream.next_out = out.bindMemory(to: UInt8.self).baseAddress
                    stream.avail_out = uInt(out.count)
                    return deflate(&stream, Z_FINISH)
                }
            }
            guard result == Z_STREAM_END else { throw PlayStationInspector.InspectionError("Fixture deflate failed.") }
            block = Data(encoded.prefix(Int(stream.total_out)))
        }
        put(psar + 0x4004, 2, block.count)
        data.append(block)
        try data.write(to: url, options: .withoutOverwriting)
        try run(url)
    }
}
