import Foundation
import zlib

nonisolated final class PBPDisc {
    private static let sectorsPerBlock = 16
    private static let sectorBytes = 2352
    private static let blockBytes = sectorsPerBlock * sectorBytes
    private let file: FileHandle
    private let size: UInt64
    private let blocks: [(offset: UInt64, size: Int)]
    private let starts: [Int]
    private var cachedBlock: Int?
    private var cachedBytes = Data()
    let tracks: [PlayStationTrack]

    init(_ url: URL) throws {
        let stream = try FileHandle(forReadingFrom: url)
        let length = try stream.seekToEnd()
        func read(_ offset: UInt64, _ count: Int) throws -> Data {
            try Self.read(stream, size: length, offset: offset, count: count)
        }
        let header = try read(0, 0x28)
        guard header.prefix(4) == Data([0, 0x50, 0x42, 0x50]) else {
            throw Self.invalid("invalid container signature.")
        }
        let psar = Self.number(header, 0x24, 4)
        guard psar >= 0x28 else { throw Self.invalid("invalid disc section offset.") }
        let image = try read(psar, 16)
        guard image.prefix(12) == Data("PSISOIMG0000".utf8) else {
            throw Self.invalid("only unencrypted single-disc PlayStation EBOOT images are supported.")
        }
        guard try read(psar + 0x400, 4) != Data([0, 0x50, 0x47, 0x44]) else {
            throw Self.invalid("encrypted disc sections are unsupported.")
        }
        let toc = try read(psar + 0x800, 1020)
        guard toc[2] == 0xA0, toc[12] == 0xA1, toc[22] == 0xA2, toc[7] == 1,
              let count = Self.bcd(toc[17]), (1...99).contains(count),
              let storedFrames = Self.msf(toc, 27), storedFrames > 0 else {
            throw Self.invalid("invalid disc table of contents.")
        }
        var timing: [(start: Int, gap: Int, audio: Bool)] = []
        for id in 1...count {
            let row = (id + 2) * 10
            guard Self.bcd(toc[row + 2]) == id,
                  let start = Self.msf(toc, row + 7),
                  let gap = Self.msf(toc, row + 3), start >= gap || id == 1 else {
                throw Self.invalid("invalid timing for track \(id).")
            }
            timing.append((start, min(start, gap), toc[row] & 0x40 == 0))
        }
        guard !timing[0].audio else { throw Self.invalid("the first track must contain game data.") }
        let initialOffset = timing[0].start - timing[0].gap
        let dataStart = psar + Self.number(try read(psar + 0xBFC, 4), 0, 4)
        let blockCount = (storedFrames + Self.sectorsPerBlock - 1) / Self.sectorsPerBlock
        let tableStart = psar + 0x4000
        guard dataStart >= tableStart + UInt64(blockCount * 32) else {
            throw Self.invalid("the data overlaps the block table.")
        }
        let table = try read(tableStart, blockCount * 32)
        var dataBlocks: [(offset: UInt64, size: Int)] = []
        var previousEnd = dataStart
        for entry in 0..<blockCount {
            let row = entry * 32
            let offset = dataStart + Self.number(table, row, 4)
            let bytes = Int(Self.number(table, row + 4, 2))
            guard (1...Self.blockBytes).contains(bytes), offset >= previousEnd,
                  offset <= length && UInt64(bytes) <= length - offset else {
                throw Self.invalid("invalid compressed block \(entry + 1).")
            }
            dataBlocks.append((offset, bytes))
            previousEnd = offset + UInt64(bytes)
        }

        var descriptions: [PlayStationTrack] = []
        for (index, item) in timing.enumerated() {
            let start = item.start - initialOffset
            let end = index + 1 == timing.count ? storedFrames : timing[index + 1].gap - initialOffset
            guard start >= 0, end > start, end <= storedFrames else {
                throw Self.invalid("track \(index + 1) is outside the stored disc.")
            }
            let mode: String
            if item.audio {
                mode = "AUDIO"
            } else {
                let block = dataBlocks[start / Self.sectorsPerBlock]
                let raw = try Self.decode(read(block.offset, block.size))
                let modeByte = raw[start % Self.sectorsPerBlock * Self.sectorBytes + 15]
                guard modeByte == 1 || modeByte == 2 else {
                    throw Self.invalid("unknown data sector mode on track \(index + 1).")
                }
                mode = "MODE\(modeByte)/2352"
            }
            descriptions.append(PlayStationTrack(id: index + 1, type: mode, file: url, sectorBytes: Self.sectorBytes,
                pregap: index == 0 ? initialOffset : item.start - item.gap, start: start, frames: end - start))
        }
        file = stream
        size = length
        blocks = dataBlocks
        starts = descriptions.compactMap(\.start)
        tracks = descriptions
    }

    func sector(track: PlayStationTrack, block: Int) throws -> Data {
        guard (0..<(track.frames ?? 0)).contains(block) else { throw Self.invalid("sector outside the track.") }
        let frame = starts[track.id - 1] + block
        let index = frame / Self.sectorsPerBlock
        if cachedBlock != index {
            let entry = blocks[index]
            cachedBytes = try Self.decode(Self.read(file, size: size, offset: entry.offset, count: entry.size))
            cachedBlock = index
        }
        let offset = (frame % Self.sectorsPerBlock) * Self.sectorBytes + (track.type == "MODE1/2352" ? 16 : 24)
        return Data(cachedBytes[offset..<(offset + 2048)])
    }

    private static func invalid(_ message: String) -> PlayStationInspector.InspectionError {
        .init("PBP: \(message)")
    }

    private static func read(_ file: FileHandle, size: UInt64, offset: UInt64, count: Int) throws -> Data {
        guard offset <= size, UInt64(count) <= size - offset else { throw invalid("truncated container.") }
        try file.seek(toOffset: offset)
        let data = try file.read(upToCount: count) ?? Data()
        guard data.count == count else { throw invalid("truncated container.") }
        return data
    }

    private static func number(_ bytes: Data, _ offset: Int, _ count: Int) -> UInt64 {
        (0..<count).reduce(0) { $0 | UInt64(bytes[offset + $1]) << (8 * $1) }
    }

    private static func bcd(_ byte: UInt8) -> Int? {
        let high = Int(byte >> 4), low = Int(byte & 15)
        return high < 10 && low < 10 ? high * 10 + low : nil
    }

    private static func msf(_ bytes: Data, _ offset: Int) -> Int? {
        guard let m = bcd(bytes[offset]), let s = bcd(bytes[offset + 1]), let f = bcd(bytes[offset + 2]),
              s < 60, f < 75 else { return nil }
        return (m * 60 + s) * 75 + f
    }

    private static func decode(_ bytes: Data) throws -> Data {
        if bytes.count == blockBytes { return bytes }
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw invalid("could not initialize the inflater.")
        }
        defer { inflateEnd(&stream) }
        var decoded = Data(count: blockBytes)
        let result = decoded.withUnsafeMutableBytes { output in
            bytes.withUnsafeBytes { input in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = output.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = uInt(output.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END, stream.total_out == blockBytes else {
            throw invalid("invalid deflated sector block.")
        }
        return decoded
    }
}
