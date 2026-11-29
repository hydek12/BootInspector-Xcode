import Foundation

nonisolated enum ClassicInstallerMedia {
    enum Failure: LocalizedError {
        case invalidImage, unsupportedChunk(Int)
        var errorDescription: String? {
            switch self {
            case .invalidImage: "Invalid classic Macintosh disk image."
            case .unsupportedChunk(let kind): "Unsupported NDIF compression type \(kind)."
            }
        }
    }

    private static func be(_ bytes: Data, _ offset: Int, _ width: Int) throws -> Int {
        guard offset >= 0, offset <= bytes.count - width else { throw Failure.invalidImage }
        return bytes[offset..<(offset + width)].reduce(0) { ($0 << 8) | Int($1) }
    }

    static func rawFloppy(_ image: Data) throws -> Data? {
        guard image.count >= 84, try be(image, 82, 2) == 0x0100, image[0] <= 63 else { return nil }
        let size = try be(image, 64, 4)
        guard [409_600, 819_200, 737_280, 1_474_560].contains(size) else { return nil }
        let tags = try be(image, 68, 4)
        guard image.count == 84 + size + tags else { throw Failure.invalidImage }
        var checksum: UInt32 = 0
        for offset in stride(from: 84, to: 84 + size, by: 2) {
            checksum &+= UInt32(image[offset]) << 8 | UInt32(image[offset + 1])
            checksum = (checksum >> 1) | (checksum << 31)
        }
        guard checksum == UInt32(try be(image, 72, 4)) else { throw Failure.invalidImage }
        return image.subdata(in: 84..<(84 + size))
    }

    static func ndifMap(_ fork: Data) throws -> Data? {
        let dataStart = try be(fork, 0, 4)
        let mapStart = try be(fork, 4, 4)
        let dataLength = try be(fork, 8, 4)
        let mapLength = try be(fork, 12, 4)
        guard dataStart + dataLength <= fork.count, mapStart + mapLength <= fork.count, mapLength >= 28 else {
            throw Failure.invalidImage
        }
        let types = mapStart + (try be(fork, mapStart + 24, 2))
        let count = (try be(fork, types, 2)) + 1
        guard types + 2 + count * 8 <= mapStart + mapLength else { throw Failure.invalidImage }
        for index in 0..<count {
            let type = types + 2 + index * 8
            guard fork[type..<(type + 4)].elementsEqual("bcem".utf8) else { continue }
            let references = types + (try be(fork, type + 6, 2))
            let resources = (try be(fork, type + 4, 2)) + 1
            guard references + resources * 12 <= mapStart + mapLength else { throw Failure.invalidImage }
            for index in 0..<resources {
                let ref = references + index * 12
                guard try be(fork, ref, 2) == 128 else { continue }
                let location = dataStart + (try be(fork, ref + 5, 3))
                let length = try be(fork, location, 4)
                guard location + 4 + length <= dataStart + dataLength else { throw Failure.invalidImage }
                return fork.subdata(in: (location + 4)..<(location + 4 + length))
            }
        }
        return nil
    }

    static func writeNDIF(_ source: URL, map: Data, to output: FileHandle, headerOnly: Bool = false) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let sourceSize = try input.seekToEnd()
        let blocks = try be(map, 68, 4)
        let maximumChunk = try be(map, 72, 4)
        let base = try be(map, 76, 4)
        let count = try be(map, 124, 4)
        guard [10, 11, 12].contains(try be(map, 0, 2)), try be(map, 84, 4) == 0,
              count >= 2, count <= (map.count - 128) / 12, blocks > 0, blocks <= 4_194_304,
              maximumChunk > 0, maximumChunk <= 65_536,
              try be(map, 128, 3) == 0,
              try be(map, 128 + (count - 1) * 12, 3) == blocks,
              map[128 + (count - 1) * 12 + 3] == 255 else { throw Failure.invalidImage }
        let targetSize = headerOnly ? min(blocks * 512, 1536) : blocks * 512
        var written = 0
        for index in 0..<(count - 1) {
            try Task.checkCancellation()
            if written == targetSize { break }
            let row = 128 + index * 12
            let sectors = try be(map, row + 12, 3) - be(map, row, 3)
            let kind = Int(map[row + 3])
            guard sectors > 0, sectors <= maximumChunk || kind == 0 else { throw Failure.invalidImage }
            let length = sectors * 512
            let take = min(length, targetSize - written)
            written += take
            if kind == 0 {
                try output.seek(toOffset: UInt64(written))
                continue
            }
            guard kind == 2 || kind == 131 else { throw Failure.unsupportedChunk(kind) }
            let start = base + (try be(map, row + 4, 4))
            let size = try be(map, row + 8, 4)
            guard size > 0, size <= length * 2, UInt64(start + size) <= sourceSize else { throw Failure.invalidImage }
            try input.seek(toOffset: UInt64(start))
            guard let bytes = try input.read(upToCount: size), bytes.count == size else { throw Failure.invalidImage }
            let decoded = kind == 2 ? bytes : try adc(bytes, size: length)
            guard decoded.count == length else { throw Failure.invalidImage }
            try output.write(contentsOf: decoded.prefix(take))
        }
        guard written == targetSize else { throw Failure.invalidImage }
        try output.truncate(atOffset: UInt64(targetSize))
    }

    static func adc(_ input: Data, size: Int) throws -> Data {
        var decoded: [UInt8] = []
        decoded.reserveCapacity(size)
        var cursor = 0
        while cursor < input.count {
            let opcode = Int(input[cursor])
            cursor += 1
            if opcode & 128 != 0 {
                let length = (opcode & 127) + 1
                guard cursor + length <= input.count, decoded.count + length <= size else { throw Failure.invalidImage }
                decoded.append(contentsOf: input[cursor..<(cursor + length)])
                cursor += length
            } else {
                let wide = opcode & 64 != 0
                let length = wide ? (opcode & 63) + 4 : (opcode >> 2) + 3
                let distance = wide ? try be(input, cursor, 2) + 1 : (opcode & 3) * 256 + (try be(input, cursor, 1)) + 1
                cursor += wide ? 2 : 1
                guard distance <= decoded.count, decoded.count + length <= size else { throw Failure.invalidImage }
                for _ in 0..<length { decoded.append(decoded[decoded.count - distance]) }
            }
        }
        guard decoded.count == size else { throw Failure.invalidImage }
        return Data(decoded)
    }
}

extension ClassicInstallerMedia {
    static func needsMountedInstaller(_ entry: MacInstallerCatalog.Entry, root: URL) throws -> Bool {
        guard entry.media.count == 1, let source = entry.media.first else { return false }
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        try input.seek(toOffset: 1024)
        let rawHeader = try input.read(upToCount: 126) ?? Data()
        if size.isMultiple(of: 512), rawHeader.count == 126 {
            if isHFSPlusHeader(rawHeader) { return true }
            if rawHeader.prefix(2).elementsEqual("BD".utf8) { return false }
        }
        guard let fork = try? Data(contentsOf: URL(fileURLWithPath: source.path + "/..namedfork/rsrc"),
                                   options: .mappedIfSafe),
              !fork.isEmpty, let map = try ndifMap(fork) else { return false }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ndif-header-\(UUID().uuidString)")
        try Data().write(to: temp, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temp) }
        let handle = try FileHandle(forUpdating: temp)
        defer { try? handle.close() }
        try writeNDIF(source, map: map, to: handle, headerOnly: true)
        try handle.seek(toOffset: 1024)
        return isHFSPlusHeader(try handle.read(upToCount: 126) ?? Data())
    }

    static func prepareOpticalInput(_ entry: MacInstallerCatalog.Entry, root: URL, in directory: URL) throws
        -> (image: URL, volumeName: String?) {
        guard entry.media.count == 1, let source = entry.media.first else {
            throw MacHybridImage.Failure("Choose one installer with a single Macintosh disk image.")
        }
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        let target = directory.appendingPathComponent(source.lastPathComponent)
        let image = try prepareImage(source, to: target)
        if let fork = try? Data(contentsOf: URL(fileURLWithPath: source.path + "/..namedfork/rsrc"), options: .mappedIfSafe),
           !fork.isEmpty, let map = try? ndifMap(fork), map.count >= 68, map[4] > 0, map[4] <= 63 {
            return (image, String(data: map[5..<(5 + Int(map[4]))], encoding: .macOSRoman))
        }
        return (image, nil)
    }

    static func hasHFSPlusVolume(_ image: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: image)
        defer { try? handle.close() }
        try handle.seek(toOffset: 1024)
        let extended = isHFSPlusHeader(try handle.read(upToCount: 126) ?? Data())
        if extended { try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: image.path) }
        return extended
    }

    static func isHFSPlusHeader(_ signature: Data) -> Bool {
        ["H+", "HX"].contains {
            signature.prefix(2).elementsEqual($0.utf8) ||
                (signature.count >= 126 && signature.prefix(2).elementsEqual("BD".utf8)
                 && signature[124..<126].elementsEqual($0.utf8))
        }
    }

    static func prepare(_ entries: [MacInstallerCatalog.Entry], in destination: URL,
                        opticalDonor: URL? = nil, mountedInstaller: URL? = nil, preparedInstaller: URL? = nil,
                        includeUpdates: Bool = false) throws -> URL {
        let fm = FileManager.default
        let single = entries.count == 1 ? entries.first : nil
        if opticalDonor != nil {
            if single?.isUpdateOnly == true {
                throw MacHybridImage.Failure("This release contains an update. Choose a full system installer for bootable optical export.")
            }
            guard single?.canBuildOptical == true else {
                throw MacHybridImage.Failure("Choose one system installer with a single Macintosh disk image for optical export.")
            }
        }
        let title = single.map(mediaTitle) ?? "Anthology Installer Media"
        let folderName = opticalDonor == nil ? title : "\(title) - Optical Export"
        let output = destination.appendingPathComponent(folderName, isDirectory: true)
        if fm.fileExists(atPath: output.path) {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: output])
        }
        let staging = destination.appendingPathComponent(".anthology-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        if let opticalDonor, let single, let preparedInstaller {
            let filename = "\(title) - Bootable Optical.iso"
            try MacInstallerOpticalImage.build(donor: opticalDonor, installer: preparedInstaller,
                                               release: single.release, language: single.language,
                                               destination: staging.appendingPathComponent(filename),
                                               mountedInstaller: mountedInstaller, includeUpdates: includeUpdates)
            try Task.checkCancellation()
            try fm.moveItem(at: staging, to: output)
            return output.appendingPathComponent(filename)
        }
        var warnings: [String] = []
        var manifest = "Release\tLanguage\tMedia folder\n"
        for entry in entries {
            let relative = "\(entry.release)/\(entry.folder.lastPathComponent)"
            let folder = staging.appendingPathComponent(relative, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            manifest += "\(entry.release)\t\(entry.language)\t\(relative)\n"
            for source in entry.media {
                let suffix = String(source.path.dropFirst(entry.folder.path.count + 1))
                let relativeFile = folder.appendingPathComponent(suffix)
                let stem = entry.media.count == 1 ? mediaTitle(entry)
                    : "\(mediaTitle(entry)) - \(source.deletingPathExtension().lastPathComponent)"
                let basename = source.pathExtension.isEmpty ? stem : "\(stem).\(source.pathExtension)"
                let target = relativeFile.deletingLastPathComponent().appendingPathComponent(basename)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let prepared: URL
                do {
                    prepared = try prepareImage(source, to: target)
                } catch let failure as Failure {
                    guard opticalDonor == nil else { throw failure }
                    try fm.copyItem(at: source, to: target)
                    warnings.append("\(relative)/\(basename) — \(failure.localizedDescription) Original media was retained.")
                    continue
                }
                if let opticalDonor {
                    let iso = staging.appendingPathComponent("\(title) - Bootable Optical.iso")
                    try MacInstallerOpticalImage.build(donor: opticalDonor, installer: prepared,
                                                       release: entry.release, language: entry.language, destination: iso,
                                                       mountedInstaller: mountedInstaller, includeUpdates: includeUpdates)
                }
            }
        }
        try manifest.write(to: staging.appendingPathComponent("Installer Selection.tsv"), atomically: true, encoding: .utf8)
        if !warnings.isEmpty {
            try warnings.joined(separator: "\n").write(
                to: staging.appendingPathComponent("Media Conversion Report.txt"), atomically: true, encoding: .utf8
            )
        }
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: output)
        if opticalDonor != nil { return output.appendingPathComponent("\(title) - Bootable Optical.iso") }
        return output
    }

    private static func mediaTitle(_ entry: MacInstallerCatalog.Entry) -> String {
        let classic = ["7.0", "7.1", "7.5"].contains { entry.release.hasPrefix($0) }
        let release = classic ? "System \(entry.release)" : entry.release
        return "\(release) - \(entry.language)"
    }

    private static func prepareImage(_ source: URL, to target: URL) throws -> URL {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        try input.seek(toOffset: 1024)
        let signature = try input.read(upToCount: 2)
        let raw = target.appendingPathExtension("raw")
        if size <= 2_000_000, let floppy = try rawFloppy(Data(contentsOf: source)) {
            try floppy.write(to: raw, options: .withoutOverwriting)
            return raw
        }
        let alreadyRaw = size.isMultiple(of: 512) && signature.map {
            ["BD", "H+", "HX"].contains(String(decoding: $0, as: UTF8.self))
        } == true
        if !alreadyRaw,
           let fork = try? Data(contentsOf: URL(fileURLWithPath: source.path + "/..namedfork/rsrc"),
                                options: .mappedIfSafe),
           !fork.isEmpty, let map = try ndifMap(fork) {
            try Data().write(to: raw, options: .withoutOverwriting)
            do {
                let handle = try FileHandle(forWritingTo: raw)
                defer { try? handle.close() }
                try writeNDIF(source, map: map, to: handle)
            } catch {
                try FileManager.default.removeItem(at: raw)
                throw error
            }
            let handle = try FileHandle(forReadingFrom: raw)
            defer { try? handle.close() }
            try handle.seek(toOffset: 1024)
            if let signature = try handle.read(upToCount: 2),
               ["H+", "HX"].contains(String(decoding: signature, as: UTF8.self)) {
                let mountable = target.deletingPathExtension().appendingPathExtension("dmg")
                try FileManager.default.moveItem(at: raw, to: mountable)
                try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: mountable.path)
                return mountable
            }
            return raw
        }
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }
}
