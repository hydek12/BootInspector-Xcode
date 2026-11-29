import Foundation

/// Rebuilds a narrow ISO 9660 / UDF bridge layout with a user-supplied, boot-tested
/// Macintosh optical donor. UDF partition-relative addresses remain unchanged.
nonisolated enum MacHybridImage {
    private static let sector = 2048
    private static let systemArea = 16 * sector
    private static let donorVolumeOffset = 98_304
    private static let donorDriverOffset = 32_768

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func build(source: URL, donor: URL, destination: URL, outputFolder: URL? = nil) throws {
        let scopes = [source, donor, outputFolder ?? destination.deletingLastPathComponent()].filter { $0.startAccessingSecurityScopedResource() }
        defer { scopes.forEach { $0.stopAccessingSecurityScopedResource() } }
        let input = try FileHandle(forReadingFrom: source)
        let boot = try FileHandle(forReadingFrom: donor)
        defer { try? input.close(); try? boot.close() }
        let sourceBytes = try input.seekToEnd()
        let donorBytes = try boot.seekToEnd()
        guard sourceBytes >= 512 * UInt64(sector), sourceBytes <= UInt64(UInt32.max) * UInt64(sector),
              sourceBytes.isMultiple(of: UInt64(sector)), donorBytes > UInt64(donorVolumeOffset + sector),
              donorBytes < 1_073_741_824, donorBytes.isMultiple(of: UInt64(sector)) else {
            throw Failure("Unsupported source or Macintosh donor size.")
        }
        let sourceBlocks = Int(sourceBytes) / sector
        let driverBlocks = (donorVolumeOffset - donorDriverOffset) / sector
        var header = try read(input, at: 0, count: systemArea)
        guard header.allSatisfy({ $0 == 0 }) else { throw Failure("The source must have an unused ISO system area.") }
        let sample = try read(boot, at: 0, count: donorVolumeOffset + sector)
        guard sample.prefix(2) == Data("ER".utf8),
              sample[donorVolumeOffset..<(donorVolumeOffset + 2)].elementsEqual("LK".utf8),
              sample[(donorVolumeOffset + 1024)..<(donorVolumeOffset + 1026)].elementsEqual("BD".utf8) else {
            throw Failure("Choose a boot-tested optical donor with the supported classic HFS layout.")
        }

        // The physical 512-byte map is authoritative for these optical donors.
        // Some original Toast images carry trailing padding and repeat the HFS
        // extent in 512-byte units even in their 2048-byte map.
        let hfsEntry = sample.subdata(in: 1024..<1536)
        let hfsBytes = number(hfsEntry, 12, 4, big: true) * 512
        guard hfsEntry.prefix(2).elementsEqual("PM".utf8),
              hfsEntry.readASCII(at: 48, length: 32) == "Apple_HFS",
              number(hfsEntry, 8, 4, big: true) * 512 == donorVolumeOffset,
              hfsBytes >= 2 * sector, hfsBytes.isMultiple(of: sector),
              UInt64(donorVolumeOffset + hfsBytes) <= donorBytes else {
            throw Failure("The donor has an invalid classic HFS partition extent.")
        }
        let hfsBlocks = hfsBytes / sector
        let shift = driverBlocks + hfsBlocks
        guard sourceBlocks + shift <= Int(UInt32.max / 4) else {
            throw Failure("The hybrid exceeds the Apple Partition Map range.")
        }

        var patches: [Int: Data] = [:]
        let anchor = try read(input, at: 256 * sector, count: sector)
        var tail = try read(input, at: (sourceBlocks - 1) * sector, count: sector)
        guard validTag(anchor, 2, at: 256), validTag(tail, 2, at: sourceBlocks - 1),
              anchor[16..<32] == tail[16..<32] else { throw Failure("Expected matching primary and final UDF anchors.") }
        let alternate = try read(input, at: (sourceBlocks - 257) * sector, count: sector)
        guard !validTag(alternate, 2, at: sourceBlocks - 257) else {
            throw Failure("This source has an extra UDF anchor layout that is unsupported.")
        }
        var partitionStart: Int?
        for pair in [16, 24] {
            let size = number(anchor, pair, 4)
            let start = number(anchor, pair + 4, 4)
            guard size >= sector, size <= 64 * sector, size.isMultiple(of: sector),
                  start >= 18, start + size / sector < 256 else { throw Failure("Unsupported UDF descriptor sequence.") }
            var foundPartition = false
            var foundLogicalVolume = false
            for block in start..<(start + size / sector) {
                var data = try read(input, at: block * sector, count: sector)
                let kind = number(data, 0, 2)
                if kind == 0 { continue }
                guard validTag(data, kind, at: block) else { throw Failure("Corrupt UDF descriptor tag.") }
                switch kind {
                case 5:
                    let first = number(data, 188, 4)
                    let length = number(data, 192, 4)
                    guard !foundPartition, first > 256, length >= 1, first + length <= sourceBlocks,
                          partitionStart == nil || partitionStart == first else {
                        throw Failure("Expected one matching physical partition in both UDF descriptor sequences.")
                    }
                    partitionStart = first
                    foundPartition = true
                    put(first + shift, in: &data, at: 188)
                    refreshTag(&data, at: block)
                    patches[block] = data
                case 6:
                    guard !foundLogicalVolume, number(data, 212, 4) == sector,
                          number(data, 264, 4) == 6, number(data, 268, 4) == 1,
                          data[440] == 1, data[441] == 6,
                          number(data, 432, 4) > 0, (18..<256).contains(number(data, 436, 4)),
                          number(data, 432, 4) <= (256 - number(data, 436, 4)) * sector else {
                        throw Failure("Expected one UDF Type 1 map and an early integrity sequence.")
                    }
                    foundLogicalVolume = true
                case 7:
                    guard number(data, 20, 4) == 0 else { throw Failure("UDF unallocated extents require a different layout.") }
                case 1, 4, 8: break
                default: throw Failure("Unsupported UDF volume descriptor.")
                }
            }
            guard foundPartition, foundLogicalVolume else { throw Failure("Incomplete UDF descriptor sequence.") }
        }
        guard let cut = partitionStart, cut * sector < Int(UInt32.max) else { throw Failure("The Macintosh boot area must start early in the image.") }
        refreshTag(&tail, at: sourceBlocks - 1 + shift)
        patches[sourceBlocks - 1] = tail

        var volume = try read(input, at: systemArea, count: sector)
        let terminator = try read(input, at: 17 * sector, count: sector)
        guard volume.prefix(7) == Data([1, 67, 68, 48, 48, 49, 1]),
              terminator.prefix(7) == Data([255, 67, 68, 48, 48, 49, 1]),
              number(volume, 128, 2) == sector, number(volume, 80, 4) == sourceBlocks else {
            throw Failure("Expected a single primary ISO 9660 volume without additional namespaces.")
        }
        let pathBytes = number(volume, 132, 4)
        let root = number(volume, 158, 4)
        let rootBytes = number(volume, 166, 4)
        guard root > 256, root < cut, rootBytes > 0, pathBytes > 0 else { throw Failure("Invalid ISO root or path table.") }
        putBoth(sourceBlocks + shift, in: &volume, at: 80)
        patches[16] = volume
        // Directory and path-table structures must stay before the insertion.
        for (field, big) in [(140, false), (144, false), (148, true), (152, true)] {
            let start = number(volume, field, 4, big: big)
            if start == 0 { continue }
            guard start > 256, start < cut, pathBytes <= (cut - start) * sector else {
                throw Failure("ISO path table overlaps the insertion.")
            }
            let paths = try read(input, at: start * sector, count: pathBytes)
            var pos = 0
            while pos < paths.count {
                guard pos + 8 <= paths.count, paths[pos] > 0, paths[pos + 1] == 0,
                      number(paths, pos + 2, 4, big: big) < cut else {
                    throw Failure("An ISO directory path requires relocation.")
                }
                pos += 8 + (Int(paths[pos]) + 1) / 2 * 2
            }
            guard pos == paths.count else { throw Failure("Malformed ISO path table.") }
        }
        var todo = [(root, rootBytes)]
        var visited = Set<Int>()
        while let (start, length) = todo.popLast() {
            if !visited.insert(start).inserted { continue }
            guard start > 256, start < cut, length > 0, length.isMultiple(of: sector), length <= (cut - start) * sector else {
                throw Failure("An ISO directory requires relocation.")
            }
            for block in start..<(start + length / sector) {
                var data = try read(input, at: block * sector, count: sector)
                var offset = 0
                var changed = false
                while offset < data.count, data[offset] > 0 {
                    let count = Int(data[offset])
                    guard count >= 34, offset + count <= sector, data[offset + 1] == 0,
                          data[offset + 26] == 0, data[offset + 27] == 0 else {
                        throw Failure("Unsupported ISO directory record.")
                    }
                    let loc = number(data, offset + 2, 4)
                    let size = number(data, offset + 10, 4)
                    let blocks = (size + sector - 1) / sector
                    guard number(data, offset + 6, 4, big: true) == loc,
                          number(data, offset + 14, 4, big: true) == size,
                          loc <= sourceBlocks, blocks <= sourceBlocks - loc else {
                        throw Failure("Invalid ISO extent.")
                    }
                    if data[offset + 25] & 2 != 0 {
                        todo.append((loc, size))
                    } else if size > 0 {
                        guard loc >= cut || loc + blocks <= cut else { throw Failure("An ISO file crosses the insertion.") }
                        if loc >= cut {
                            putBoth(loc + shift, in: &data, at: offset + 2)
                            changed = true
                        }
                    }
                    offset += count
                }
                if changed { patches[block] = data }
            }
        }

        header.replaceSubrange(0..<512, with: sample[0..<512])
        guard number(sample, 16, 2, big: true) == 1,
              number(sample, 18, 4, big: true) == donorDriverOffset / sector else {
            throw Failure("Unsupported Macintosh driver descriptor.")
        }
        put(sourceBlocks + shift, in: &header, at: 4, big: true)
        put(cut, in: &header, at: 18, big: true)
        for (stride, entries) in [(512, [1, 2, 4]), (2048, [1, 2, 3])] {
            for (i, old) in entries.enumerated() {
                let base = stride * old
                var entry = sample.subdata(in: base..<(base + 512))
                guard entry.prefix(2) == Data("PM".utf8) else { throw Failure("Invalid Macintosh donor partition map.") }
                let type = entry.readASCII(at: 48, length: 32)
                let start: Int
                let length: Int
                switch type {
                case "Apple_Driver43":
                    guard number(entry, 8, 4, big: true) * stride == donorDriverOffset,
                          number(entry, 12, 4, big: true) * stride == donorVolumeOffset - donorDriverOffset else {
                        throw Failure("Unknown optical driver extent.")
                    }
                    start = cut * sector / stride
                    length = driverBlocks * sector / stride
                case "Apple_HFS":
                    let donorStart = number(entry, 8, 4, big: true)
                    let donorLength = number(entry, 12, 4, big: true)
                    let units = stride == sector && donorStart * 512 == donorVolumeOffset ? 512 : stride
                    guard donorStart * units == donorVolumeOffset,
                          donorLength * units == hfsBytes else {
                        throw Failure("Unknown donor HFS extent.")
                    }
                    start = (cut + driverBlocks) * sector / stride
                    length = hfsBlocks * sector / stride
                case "Apple_partition_map":
                    start = 1
                    length = 3
                default: throw Failure("Unexpected Macintosh donor partition type.")
                }
                put(3, in: &entry, at: 4, big: true)
                put(start, in: &entry, at: 8, big: true)
                put(length, in: &entry, at: 12, big: true)
                put(length, in: &entry, at: 84, big: true)
                let destination = (i + 1) * stride
                header.replaceSubrange(destination..<(destination + 512), with: entry)
            }
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw Failure("Choose a new output file.") }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".bootinspector-\(UUID().uuidString)")
        try Data().write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? output.close() }
        try output.write(contentsOf: header)
        try copy(input, to: output, start: systemArea, length: cut * sector - systemArea)
        try copy(boot, to: output, start: donorDriverOffset, length: (driverBlocks + hfsBlocks) * sector)
        try copy(input, to: output, start: cut * sector, length: (sourceBlocks - cut) * sector)
        for (block, data) in patches {
            try output.seek(toOffset: UInt64((block + (block >= cut ? shift : 0)) * sector))
            try output.write(contentsOf: data)
        }
        try output.close()
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    private static func copy(_ source: FileHandle, to destination: FileHandle, start: Int, length: Int) throws {
        try source.seek(toOffset: UInt64(start))
        var remaining = length
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try source.read(upToCount: min(remaining, 4 * 1024 * 1024)), !chunk.isEmpty else {
                throw Failure("An input ended during the copy.")
            }
            try destination.write(contentsOf: chunk)
            remaining -= chunk.count
        }
    }

    private static func read(_ file: FileHandle, at offset: Int, count: Int) throws -> Data {
        try file.seek(toOffset: UInt64(offset))
        guard let data = try file.read(upToCount: count), data.count == count else { throw Failure("Truncated disc image.") }
        return data
    }

    private static func number(_ data: Data, _ offset: Int, _ bytes: Int, big: Bool = false) -> Int {
        (0..<bytes).reduce(0) { $0 | Int(data[offset + $1]) << (8 * (big ? bytes - $1 - 1 : $1)) }
    }

    private static func put(_ value: Int, in data: inout Data, at offset: Int, big: Bool = false) {
        for i in 0..<4 {
            data[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * (big ? 3 - i : i)))
        }
    }

    private static func putBoth(_ value: Int, in data: inout Data, at offset: Int) {
        put(value, in: &data, at: offset)
        put(value, in: &data, at: offset + 4, big: true)
    }

    private static func validTag(_ data: Data, _ id: Int, at block: Int) -> Bool {
        let length = number(data, 10, 2)
        guard number(data, 0, 2) == id, number(data, 12, 4) == block, length <= sector - 16 else { return false }
        var copy = data
        refreshTag(&copy, at: block)
        return copy[0..<16] == data[0..<16]
    }

    private static func refreshTag(_ data: inout Data, at block: Int) {
        put(block, in: &data, at: 12)
        let length = number(data, 10, 2)
        var crc: UInt16 = 0
        for byte in data[16..<(16 + length)] {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        data[8] = UInt8(truncatingIfNeeded: crc)
        data[9] = UInt8(crc >> 8)
        data[4] = 0
        data[4] = data.prefix(16).reduce(0, &+)
    }
}
