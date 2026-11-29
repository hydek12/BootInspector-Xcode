import Foundation

nonisolated enum CueConversion {
    private static let fileLine = try! NSRegularExpression(
        pattern: #"^([ \t]*FILE[ \t]+)(?:"([^"]+)"|(.+?))[ \t]+([A-Z0-9]+)[ \t]*$"#,
        options: .caseInsensitive
    )

    static func export(cue: URL, to parent: URL, ffmpeg: URL?, chdman: URL?) throws -> URL {
        let granted = [cue, parent, ffmpeg, chdman].compactMap { $0 }.filter {
            $0.startAccessingSecurityScopedResource()
        }
        defer { for url in granted { url.stopAccessingSecurityScopedResource() } }
        let fs = FileManager.default
        let basename = cue.deletingPathExtension().lastPathComponent
        let final = parent.appendingPathComponent(basename + " - Converted", isDirectory: true)
        guard !fs.fileExists(atPath: final.path) else {
            throw PlayStationInspector.InspectionError("A converted folder already exists. Choose another destination.")
        }
        let token = ".bootinspector-" + UUID().uuidString
        let staging = fs.temporaryDirectory.appendingPathComponent(token, isDirectory: true)
        try fs.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fs.removeItem(at: staging) }

        let text = try PlayStationInspector.readDescriptor(cue)
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var rewritten: [String] = []
        var count = 0
        for line in lines {
            let raw = line as NSString
            guard let match = fileLine.firstMatch(in: line, range: NSRange(location: 0, length: raw.length)) else {
                if line.split(whereSeparator: \.isWhitespace).first?.uppercased() == "FILE" {
                    throw PlayStationInspector.InspectionError("Invalid CUE FILE declaration: \(line)")
                }
                rewritten.append(line)
                continue
            }
            count += 1
            let quoted = match.range(at: 2)
            let name = raw.substring(with: quoted.location == NSNotFound ? match.range(at: 3) : quoted)
            let format = raw.substring(with: match.range(at: 4)).uppercased()
            let source = URL(fileURLWithPath: name, relativeTo: cue.deletingLastPathComponent()).standardizedFileURL
            let isMP3 = format == "MP3"
            let outputName = String(format: "%02d", count) + "-" +
                (isMP3 ? source.deletingPathExtension().lastPathComponent + ".wav" : source.lastPathComponent)
            let output = staging.appendingPathComponent(outputName)
            if isMP3 {
                guard let ffmpeg else {
                    throw PlayStationInspector.InspectionError("Select an executable FFmpeg to convert MP3 tracks.")
                }
                let input = staging.appendingPathComponent("input-\(count).mp3")
                try fs.copyItem(at: source, to: input)
                try PlayStationInspector.runDiscTool(ffmpeg,
                    arguments: ["-nostdin", "-v", "error", "-i", input.path, "-map", "0:a:0",
                                "-ac", "2", "-ar", "44100", "-c:a", "pcm_s16le", output.path],
                    in: staging, timeout: 180)
                try fs.removeItem(at: input)
            } else {
                try fs.copyItem(at: source, to: output)
            }
            let prefix = raw.substring(with: match.range(at: 1))
            rewritten.append("\(prefix)\"\(outputName)\" \(isMP3 ? "WAVE" : format)")
        }
        guard count > 0 else { throw PlayStationInspector.InspectionError("The CUE has no track files.") }

        let newCue = staging.appendingPathComponent(cue.lastPathComponent)
        try rewritten.joined(separator: "\n").write(to: newCue, atomically: true, encoding: .utf8)
        if let chdman {
            let chd = staging.appendingPathComponent(basename + ".chd")
            try PlayStationInspector.runDiscTool(chdman,
                arguments: ["createcd", "-i", newCue.path, "-o", chd.path], in: staging, timeout: 900)
            try PlayStationInspector.runDiscTool(chdman,
                arguments: ["verify", "-i", chd.path], in: staging, timeout: 900)
        }
        let publishing = parent.appendingPathComponent(token, isDirectory: true)
        defer { try? fs.removeItem(at: publishing) }
        try fs.moveItem(at: staging, to: publishing)
        try fs.moveItem(at: publishing, to: final)
        return final
    }
}
