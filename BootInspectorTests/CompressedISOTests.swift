import Compression
import Foundation
import Testing
@testable import BootInspector

struct CompressedISOTests {
    @Test func readsCompressedAndStoredSectors() throws {
        try fixture("CISO", codec: COMPRESSION_ZLIB)
        try fixture("ZISO", codec: COMPRESSION_LZ4_RAW)
    }

    private func fixture(_ signature: String, codec: compression_algorithm) throws {
        var first = Data(count: 2048)
        first.replaceSubrange(0..<16, with: "SEGA SEGASATURN ".utf8)
        var compressed = Data(count: 2048)
        let length = compressed.withUnsafeMutableBytes { output in
            first.withUnsafeBytes { input in
                compression_encode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, output.count,
                    input.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, codec)
            }
        }
        #expect(length > 0 && length < 2048)
        // A nonzero alignment shift requires padding after the compressed block.
        let end = (36 + length + 3) / 4 * 4
        var header = Data(count: 36)
        header.replaceSubrange(0..<4, with: signature.utf8)
        func put(_ offset: Int, _ count: Int, _ value: UInt64) {
            for i in 0..<count { header[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
        }
        put(4, 4, 24)
        put(8, 8, 4096)
        put(16, 4, 2048)
        header[20] = 1
        header[21] = 2
        put(24, 4, 9)
        put(28, 4, 0x8000_0000 | UInt64(end / 4))
        put(32, 4, UInt64((end + 2048) / 4))
        header.append(compressed.prefix(length))
        header.append(Data(count: end - header.count))
        header.append(Data(repeating: 0x5A, count: 2048))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(signature == "CISO" ? "cso" : "zso")
        defer { try? FileManager.default.removeItem(at: file) }
        try header.write(to: file, options: .withoutOverwriting)
        let image = try CompressedISO(file)
        #expect(try image.sector(0) == first)
        #expect(try image.sector(1) == Data(repeating: 0x5A, count: 2048))
        #expect(try PlayStationInspector.inspect(file).saturn != nil)
        try header.dropLast().write(to: file)
        #expect(throws: PlayStationInspector.InspectionError.self) { try CompressedISO(file) }
    }
}
