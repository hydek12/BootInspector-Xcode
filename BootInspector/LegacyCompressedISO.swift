import Darwin
import Foundation
import zlib

nonisolated final class LegacyCompressedISO {
    private enum Storage: UInt64 { case zero, raw, zlib, bzip2 }

    private struct Chunk {
        let offset: UInt64
        let length: Int
        let storage: Storage
    }

    private static let sectorSize = 2048
    private let file: FileHandle
    private let blocks: [Chunk]
    private let blockSize: Int
    private let expandedSize: Int
    private var cached: (index: Int, bytes: Data)?
    let frames: Int

    init(_ url: URL, format: String) throws {
        let input = try FileHandle(forReadingFrom: url)
        let fileSize = try input.seekToEnd()
        try input.seek(toOffset: 0)
        let header = try input.read(upToCount: 48) ?? Data()
        let layout = try format == "dax"
            ? Self.dax(header, input, fileSize)
            : Self.isz(header, input, fileSize)
        file = input
        blocks = layout.chunks
        blockSize = layout.blockSize
        expandedSize = layout.size
        frames = layout.size / Self.sectorSize
    }

    func sector(_ index: Int) throws -> Data {
        guard (0..<frames).contains(index) else { throw Self.invalid("Sector is outside the image.") }
        let absolute = index * Self.sectorSize
        let block = absolute / blockSize
        if cached?.index != block {
            let chunk = blocks[block]
            let size = min(blockSize, expandedSize - block * blockSize)
            let data = try Self.read(file, at: chunk.offset, count: chunk.length)
            let bytes: Data
            switch chunk.storage {
            case .zero: bytes = Data(count: size)
            case .raw: bytes = data.prefix(size)
            case .zlib: bytes = try Self.inflate(data, expected: size, maximum: blockSize)
            case .bzip2: bytes = try Self.bunzip(data, expected: size, maximum: blockSize)
            }
            cached = (block, bytes)
        }
        let start = absolute % blockSize
        guard let bytes = cached?.bytes else { throw Self.invalid("Missing decoded chunk.") }
        return bytes.subdata(in: start..<(start + Self.sectorSize))
    }

    private typealias Layout = (chunks: [Chunk], blockSize: Int, size: Int)

    private static func dax(_ header: Data, _ file: FileHandle, _ fileSize: UInt64) throws -> Layout {
        guard header.count >= 32, header.starts(with: [68, 65, 88, 0]) else {
            throw invalid("Invalid DAX header.")
        }
        let size = Int(number(header, 4, 4))
        let version = number(header, 8, 4)
        let areas = Int(number(header, 12, 4))
        let blockSize = 8192
        let count = (size + blockSize - 1) / blockSize
        guard size > 0, size.isMultiple(of: sectorSize), version <= 1,
              (version == 1 || areas == 0), areas <= count else {
            throw invalid("Invalid DAX size, version, or raw-area count.")
        }
        let tableSize = count * 6 + areas * 8
        let dataStart = UInt64(32 + tableSize)
        guard dataStart <= fileSize else { throw invalid("Truncated DAX index.") }
        let table = try read(file, at: 32, count: tableSize)
        var raw = Array(repeating: false, count: count)
        for area in 0..<areas {
            let base = count * 6 + area * 8
            let first = Int(number(table, base, 4))
            let length = Int(number(table, base + 4, 4))
            guard first < count, length > 0, length <= count - first else {
                throw invalid("Invalid DAX raw area.")
            }
            for i in first..<(first + length) {
                guard !raw[i] else { throw invalid("Overlapping DAX raw areas.") }
                raw[i] = true
            }
        }
        var previousEnd = dataStart
        let chunks = try (0..<count).map { i in
            let offset = number(table, i * 4, 4)
            let length = Int(number(table, count * 4 + i * 2, 2))
            let sizeHere = min(blockSize, size - i * blockSize)
            guard offset >= previousEnd, offset <= fileSize, length > 0, UInt64(length) <= fileSize - offset,
                  !raw[i] || length == sizeHere || length == blockSize else {
                throw invalid("Invalid DAX block extent.")
            }
            previousEnd = offset + UInt64(length)
            return Chunk(offset: offset, length: length, storage: raw[i] ? .raw : .zlib)
        }
        return (chunks, blockSize, size)
    }

    private static func isz(_ header: Data, _ file: FileHandle, _ fileSize: UInt64) throws -> Layout {
        guard header.count >= 48, header.starts(with: "IsZ!".utf8), header[4] >= 48, header[5] == 1 else {
            throw invalid("Invalid ISZ header.")
        }
        guard header[16] == 0, number(header, 17, 8) == 0, header[34] == 0, number(header, 39, 4) == 0 else {
            throw invalid("Encrypted or split ISZ images require conversion to ISO.")
        }
        let size = Int(number(header, 12, 4)) * sectorSize
        let blockSize = Int(number(header, 29, 4))
        let count = Int(number(header, 25, 4))
        let width = Int(header[33])
        let tableStart = number(header, 35, 4)
        var offset = number(header, 43, 4)
        guard number(header, 10, 2) == sectorSize, size > 0,
              (sectorSize...8_388_608).contains(blockSize), blockSize.isMultiple(of: sectorSize),
              count == (size + blockSize - 1) / blockSize, count <= 4_194_304,
              offset >= UInt64(header[4]), offset <= fileSize else {
            throw invalid("Invalid ISZ sector or chunk layout.")
        }
        let table: Data
        if tableStart != 0 {
            guard (1...4).contains(width), tableStart >= UInt64(header[4]),
                  tableStart <= offset, UInt64(count * width) <= offset - tableStart else {
                throw invalid("Invalid ISZ chunk table.")
            }
            table = try read(file, at: tableStart, count: count * width)
        } else {
            table = Data()
        }
        let key: [UInt8] = [0xB6, 0x8C, 0xA5, 0xDE]
        let chunks = try (0..<count).map { i in
            let expected = min(blockSize, size - i * blockSize)
            var storage = Storage.raw
            var length = expected
            if !table.isEmpty {
                let field = (0..<width).reduce(UInt64(0)) { value, byte in
                    let index = i * width + byte
                    return value | UInt64(table[index] ^ key[index % key.count]) << (byte * 8)
                }
                let bits = width * 8 - 2
                guard let kind = Storage(rawValue: field >> bits) else { throw invalid("Invalid ISZ chunk type.") }
                storage = kind
                length = kind == .zero ? 0 : Int(field & ((1 << bits) - 1))
            }
            guard UInt64(length) <= fileSize - offset, length <= blockSize + 65_536,
                  storage == .zero || length > 0,
                  storage != .raw || length == expected || length == blockSize else {
                throw invalid("Invalid ISZ chunk extent.")
            }
            let chunk = Chunk(offset: offset, length: length, storage: storage)
            offset += UInt64(length)
            return chunk
        }
        return (chunks, blockSize, size)
    }

    private static func inflate(_ input: Data, expected: Int, maximum: Int) throws -> Data {
        var output = Data(count: maximum)
        var outputLength = uLongf(maximum)
        var inputLength = uLong(input.count)
        let status = output.withUnsafeMutableBytes { dest in
            input.withUnsafeBytes { src in
                uncompress2(dest.bindMemory(to: Bytef.self).baseAddress, &outputLength,
                            src.bindMemory(to: Bytef.self).baseAddress, &inputLength)
            }
        }
        guard status == Z_OK, inputLength == input.count, outputLength == expected || outputLength == maximum else {
            throw invalid("Invalid zlib disc chunk.")
        }
        return output.prefix(expected)
    }

    private static func bunzip(_ input: Data, expected: Int, maximum: Int) throws -> Data {
        typealias Decode = @convention(c) (UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<UInt32>?,
                                         UnsafeMutablePointer<CChar>?, UInt32, CInt, CInt) -> CInt
        guard input.count >= 4, let library = dlopen("/usr/lib/libbz2.1.0.dylib", RTLD_NOW | RTLD_LOCAL) else {
            throw invalid("Cannot decode the ISZ bzip2 chunk.")
        }
        defer { dlclose(library) }
        guard let function = dlsym(library, "BZ2_bzBuffToBuffDecompress") else { throw invalid("bzip2 is unavailable.") }
        let decode = unsafeBitCast(function, to: Decode.self)
        var bytes = input
        bytes.replaceSubrange(0..<3, with: "BZh".utf8)
        var output = Data(count: maximum)
        var length = UInt32(maximum)
        let inputLength = UInt32(bytes.count)
        let status = output.withUnsafeMutableBytes { dest in
            bytes.withUnsafeMutableBytes { src in
                decode(dest.bindMemory(to: CChar.self).baseAddress, &length,
                       src.bindMemory(to: CChar.self).baseAddress, inputLength, 0, 0)
            }
        }
        guard status == 0, length == expected || length == maximum else { throw invalid("Invalid bzip2 disc chunk.") }
        return output.prefix(expected)
    }

    private static func read(_ file: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        if count == 0 { return Data() }
        try file.seek(toOffset: offset)
        guard let bytes = try file.read(upToCount: count), bytes.count == count else { throw invalid("Truncated disc chunk.") }
        return bytes
    }

    private static func number(_ bytes: Data, _ offset: Int, _ count: Int) -> UInt64 {
        (0..<count).reduce(0) { $0 | UInt64(bytes[offset + $1]) << (8 * $1) }
    }

    private static func invalid(_ message: String) -> PlayStationInspector.InspectionError {
        .init(message)
    }
}
