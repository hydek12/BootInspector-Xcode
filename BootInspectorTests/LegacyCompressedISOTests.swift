import Foundation
import Testing
import zlib
@testable import BootInspector

struct LegacyCompressedISOTests {
    @Test func readsISZStorageModesAndDetectsRenamedImages() throws {
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        var raw = Data(count: 2048)
        raw.replaceSubrange(0..<16, with: "SEGA SEGASATURN ".utf8)
        let zlib = try compressed(raw)
        var header = Data(count: 60)
        header.replaceSubrange(0..<4, with: "IsZ!".utf8)
        header[4] = 48
        header[5] = 1
        put(2048, 10, 2, &header)
        put(4, 12, 4, &header)
        put(4, 25, 4, &header)
        put(2048, 29, 4, &header)
        header[33] = 3
        put(48, 35, 4, &header)
        put(60, 43, 4, &header)
        let bzip = try #require(Data(base64Encoded: "SVN6OTFBWSZTWcNIozkAAAZCAIQAABAACCAAMMwFU2piFA8XckU4UJDDSKM5"))
        let entries = [0x80_0000 | zlib.count, 0, 0x40_0000 | raw.count, 0xC0_0000 | bzip.count]
        for (i, value) in entries.enumerated() { put(value, 48 + 3 * i, 3, &header) }
        let key: [UInt8] = [0xB6, 0x8C, 0xA5, 0xDE]
        for i in 0..<12 { header[48 + i] ^= key[i % key.count] }
        header.append(zlib)
        header.append(raw)
        header.append(bzip)
        let file = try fixture.write("renamed.bin", header)
        #expect(try DiscImageType.detect(file) == .playStation("isz"))
        let image = try LegacyCompressedISO(file, format: "isz")
        #expect(try image.sector(0) == raw)
        #expect(try image.sector(1) == Data(count: 2048))
        #expect(try image.sector(2) == raw)
        #expect(try image.sector(3) == Data(repeating: 90, count: 2048))
        #expect(try PlayStationInspector.inspect(file, detectedFormat: "isz").saturn != nil)
        header[16] = 1
        try header.write(to: file)
        #expect(throws: PlayStationInspector.InspectionError.self) { try LegacyCompressedISO(file, format: "isz") }
    }

    @Test func readsDAXAndRejectsCorruptExtents() throws {
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        var raw = Data(count: 8192)
        raw.replaceSubrange(0..<16, with: "SEGA SEGASATURN ".utf8)
        let zipped = try compressed(raw)
        let tail = Data(repeating: 0x42, count: 2048)
        var bytes = Data(count: 52)
        bytes.replaceSubrange(0..<4, with: [68, 65, 88, 0])
        put(raw.count + tail.count, 4, 4, &bytes)
        put(1, 8, 4, &bytes)
        put(1, 12, 4, &bytes)
        put(52, 32, 4, &bytes)
        put(52 + zipped.count, 36, 4, &bytes)
        put(zipped.count, 40, 2, &bytes)
        put(tail.count, 42, 2, &bytes)
        put(1, 44, 4, &bytes)
        put(1, 48, 4, &bytes)
        bytes.append(zipped)
        bytes.append(tail)
        let output = try fixture.write("game.dax", bytes)
        #expect(try DiscImageType.detect(output, requireContainerSignature: true) == .playStation("dax"))
        let reader = try LegacyCompressedISO(output, format: "dax")
        #expect(reader.frames == 5)
        #expect(try reader.sector(3) == Data(count: 2048))
        #expect(try reader.sector(4) == tail)
        #expect(try PlayStationInspector.inspect(output).saturn != nil)
        try bytes.dropLast().write(to: output)
        #expect(throws: PlayStationInspector.InspectionError.self) { try LegacyCompressedISO(output, format: "dax") }
        let impostor = try fixture.write("cache.isz", Data("fake".utf8))
        #expect(try DiscImageType.detect(impostor, requireContainerSignature: true) == .unknown)
    }

    private func put(_ value: Int, _ offset: Int, _ width: Int, _ bytes: inout Data) {
        for i in 0..<width { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }

    private func compressed(_ data: Data) throws -> Data {
        var length = compressBound(uLong(data.count))
        var output = Data(count: Int(length))
        let status = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compress(destination.bindMemory(to: Bytef.self).baseAddress, &length,
                         source.bindMemory(to: Bytef.self).baseAddress, uLong(data.count))
            }
        }
        try #require(status == Z_OK)
        return output.prefix(Int(length))
    }
}
