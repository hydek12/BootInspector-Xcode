import Foundation

nonisolated enum MDSDescriptor {
    static func tracks(in descriptor: URL) throws -> [PlayStationTrack] {
        let file = try FileHandle(forReadingFrom: descriptor)
        defer { try? file.close() }
        let data = try file.read(upToCount: 1_048_577) ?? Data()
        func invalid(_ message: String) -> PlayStationInspector.InspectionError {
            .init("MDS: \(message)")
        }
        func field(_ offset: Int, _ width: Int) -> UInt64 {
            (0..<width).reduce(0) { $0 | UInt64(data[offset + $1]) << (8 * $1) }
        }
        func contains(_ offset: Int, _ length: Int) -> Bool {
            offset >= 0 && offset <= data.count && length <= data.count - offset
        }
        guard data.count <= 1_048_576, contains(0, 0x58),
              data.prefix(16) == Data("MEDIA DESCRIPTOR".utf8), data[0x10] == 1 else {
            throw invalid("expected a complete version 1 descriptor.")
        }
        guard field(0x12, 2) <= 2, field(0x14, 2) == 1 else {
            throw invalid("only single-session CD images are supported.")
        }
        let session = Int(field(0x50, 4))
        guard session >= 0x58, contains(session, 0x18) else { throw invalid("invalid session offset.") }
        let table = Int(field(session + 0x14, 4))
        let count = Int(data[session + 0x0A])
        let first = Int(field(session + 0x0C, 2))
        let last = Int(field(session + 0x0E, 2))
        guard count > 0, table >= session + 0x18, contains(table, count * 0x50),
              (1...99).contains(first), (first...99).contains(last) else {
            throw invalid("invalid track table.")
        }

        func companion(at footer: Int) throws -> URL {
            var name = "*.mdf"
            if footer != 0 {
                guard contains(footer, 0x10) else { throw invalid("invalid filename block.") }
                let offset = Int(field(footer, 4))
                if offset != 0 {
                    guard contains(offset, 1), data[footer + 4] <= 1 else {
                        throw invalid("invalid track filename.")
                    }
                    let unit = Int(data[footer + 4]) + 1
                    var end = offset
                    while contains(end, unit) && field(end, unit) != 0 && end - offset < 1024 { end += unit }
                    guard contains(end, unit), field(end, unit) == 0,
                          let value = String(data: data[offset..<end], encoding: unit == 1 ? .isoLatin1 : .utf16LittleEndian),
                          !value.isEmpty else { throw invalid("invalid track filename.") }
                    name = value
                }
            }
            if name.lowercased() == "*.mdf" {
                name = descriptor.deletingPathExtension().lastPathComponent + ".mdf"
            }
            guard !name.contains("/"), !name.contains("\\"), !name.contains(":"),
                  (name as NSString).pathExtension.lowercased() == "mdf" else {
                throw invalid("only local MDF companion filenames are supported.")
            }
            let parent = descriptor.deletingLastPathComponent()
            let exact = parent.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: exact.path) { return exact }
            let matches = (try? FileManager.default.contentsOfDirectory(atPath: parent.path))?.filter {
                $0.caseInsensitiveCompare(name) == .orderedSame
            } ?? []
            return matches.count == 1 ? parent.appendingPathComponent(matches[0]) : exact
        }

        var tracks: [PlayStationTrack] = []
        for entry in 0..<count {
            let pos = table + entry * 0x50
            let id = Int(data[pos + 4])
            guard (first...last).contains(id) else { continue }
            guard !tracks.contains(where: { $0.id == id }), field(pos + 0x30, 4) == 1 else {
                throw invalid("duplicate track or split MDF storage on track \(id).")
            }
            let size = Int(field(pos + 0x10, 2))
            let mode = data[pos] & 0x0F
            let subchannel = data[pos + 1]
            let layout: String
            switch (mode, size, subchannel) {
            case (9, 2352, 0), (9, 2448, 8): layout = "AUDIO"
            case (10, 2048, 0): layout = "MODE1/2048"
            case (10, 2352, 0): layout = "MODE1/2352"
            case (10, 2448, 8): layout = "MODE1/2448"
            case (11, 2336, 0): layout = "MODE2/2336"
            case (11...13, 2352, 0): layout = "MODE2/2352"
            case (11...13, 2448, 8): layout = "MODE2/2448"
            default: throw invalid("unsupported sector mode or subchannel layout on track \(id).")
            }
            let extra = Int(field(pos + 0x0C, 4))
            guard extra > 0, contains(extra, 8) else { throw invalid("missing track length for track \(id).") }
            let frames = Int(field(extra + 4, 4))
            let pregap = Int(field(extra, 4))
            let offset = field(pos + 0x28, 8)
            let start = Int(field(pos + 0x24, 4))
            guard (1...1_000_000).contains(frames), pregap <= 1_000_000, start <= 1_000_000,
                  offset <= UInt64(Int64.max) - UInt64(frames * size) else {
                throw invalid("invalid sector boundaries on track \(id).")
            }
            let url = try companion(at: Int(field(pos + 0x34, 4)))
            tracks.append(PlayStationTrack(id: id, type: layout, file: url, sectorBytes: size,
                                            byteOffset: offset, pregap: pregap, start: start, frames: frames))
        }
        tracks.sort { $0.id < $1.id }
        guard tracks.map(\.id) == Array(first...last) else { throw invalid("incomplete track table.") }
        var ends: [URL: UInt64] = [:]
        for track in tracks {
            guard let offset = track.byteOffset, let stride = track.sectorBytes, let frames = track.frames,
                  offset >= ends[track.file, default: 0] else {
                throw invalid("overlapping MDF track data.")
            }
            ends[track.file] = offset + UInt64(frames * stride)
        }
        return tracks
    }
}
