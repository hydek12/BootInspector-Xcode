import Compression
import Foundation

nonisolated final class CompressedISO {
    private static let sectorBytes = 2048
    private let file: FileHandle
    private let entries: Data
    private let shift: Int
    private let codec: compression_algorithm
    let frames: Int

    init(_ url: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        let fileSize = try input.seekToEnd()
        try input.seek(toOffset: 0)
        let header = try input.read(upToCount: 24) ?? Data()
        guard header.count == 24 else { throw Self.invalid("truncated header.") }
        let magic = String(decoding: header.prefix(4), as: UTF8.self)
        guard (magic == "CISO" || magic == "ZISO"), header[20] == 1,
              Self.number(header, 16, 4) == Self.sectorBytes, header[21] <= 12 else {
            throw Self.invalid("expected version 1 CSO or ZSO with 2,048-byte sectors.")
        }
        let length = Self.number(header, 8, 8)
        guard length > 0, length <= 8 * 1024 * 1024 * 1024, length % UInt64(Self.sectorBytes) == 0 else {
            throw Self.invalid("invalid uncompressed image length.")
        }
        let count = Int(length) / Self.sectorBytes
        let tableBytes = (count + 1) * 4
        guard let table = try input.read(upToCount: tableBytes), table.count == tableBytes else {
            throw Self.invalid("truncated block index.")
        }

        let shift = Int(header[21])
        let padding = (1 << shift) - 1
        var prior = Self.offset(table, 0, shift)
        guard prior >= UInt64(24 + tableBytes) else { throw Self.invalid("block index overlaps the stored image.") }
        for i in 0..<count {
            let end = Self.offset(table, i + 1, shift)
            let raw = Self.number(table, i * 4, 4) & 0x8000_0000 != 0
            guard end > prior, end <= fileSize, end - prior <= UInt64(Self.sectorBytes + padding + 32),
                  !raw || end - prior >= Self.sectorBytes else {
                throw Self.invalid("invalid block extent at sector \(i).")
            }
            prior = end
        }

        file = input
        entries = table
        self.shift = shift
        codec = magic == "CISO" ? COMPRESSION_ZLIB : COMPRESSION_LZ4_RAW
        frames = count
    }

    func sector(_ index: Int) throws -> Data {
        guard (0..<frames).contains(index) else { throw Self.invalid("sector is outside the image.") }
        let start = Self.offset(entries, index, shift)
        let end = Self.offset(entries, index + 1, shift)
        let raw = Self.number(entries, index * 4, 4) & 0x8000_0000 != 0
        let count = raw ? Self.sectorBytes : Int(end - start)
        try file.seek(toOffset: start)
        guard let stored = try file.read(upToCount: count), stored.count == count else {
            throw Self.invalid("truncated block.")
        }
        if raw { return stored }
        var output = Data(count: Self.sectorBytes)
        let length = output.withUnsafeMutableBytes { target in
            stored.withUnsafeBytes { compressed in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, target.count,
                    compressed.bindMemory(to: UInt8.self).baseAddress!, compressed.count, nil, codec)
            }
        }
        guard length == Self.sectorBytes else { throw Self.invalid("invalid compressed sector \(index).") }
        return output
    }

    private static func offset(_ bytes: Data, _ index: Int, _ shift: Int) -> UInt64 {
        (number(bytes, index * 4, 4) & 0x7FFF_FFFF) << shift
    }

    private static func number(_ bytes: Data, _ offset: Int, _ count: Int) -> UInt64 {
        (0..<count).reduce(0) { $0 | UInt64(bytes[offset + $1]) << (8 * $1) }
    }

    private static func invalid(_ message: String) -> PlayStationInspector.InspectionError {
        .init("Compressed ISO: \(message)")
    }
}
