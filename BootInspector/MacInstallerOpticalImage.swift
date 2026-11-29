import Foundation

nonisolated enum MacInstallerOpticalImage {
    static var stagingTool: URL? {
        guard let tool = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("stage-classic-installer-menu"),
              FileManager.default.isExecutableFile(atPath: tool.path) else { return nil }
        return tool
    }

    static func build(donor: URL, installer: URL, release: String, language: String, destination: URL) throws {
        guard let tool = stagingTool else {
            throw MacHybridImage.Failure("This build is missing the classic HFS staging helper.")
        }
        let scoped = donor.startAccessingSecurityScopedResource()
        defer { if scoped { donor.stopAccessingSecurityScopedResource() } }
        let source = try FileHandle(forReadingFrom: donor)
        defer { try? source.close() }
        let bytes = try source.seekToEnd()
        try source.seek(toOffset: 0)
        guard bytes > 100_352, bytes < 1_073_741_824, bytes.isMultiple(of: 2048),
              let header = try source.read(upToCount: 100_352), header.count == 100_352,
              header.prefix(2).elementsEqual("ER".utf8),
              header[512..<514].elementsEqual("PM".utf8),
              header[1024..<1026].elementsEqual("PM".utf8),
              header[1072..<1081].elementsEqual("Apple_HFS".utf8),
              header[98_304..<98_306].elementsEqual("LK".utf8),
              header[99_328..<99_330].elementsEqual("BD".utf8) else {
            throw MacHybridImage.Failure("Choose a boot-tested classic HFS optical donor with an Apple Partition Map.")
        }
        let start = header[1032..<1036].reduce(0) { ($0 << 8) | Int($1) }
        let count = header[1036..<1040].reduce(0) { ($0 << 8) | Int($1) }
        guard start == 192, count >= 5, UInt64(start + count) * 512 <= bytes else {
            throw MacHybridImage.Failure("The optical donor has an invalid HFS partition.")
        }
        for label in [release, language] {
            guard !label.isEmpty, label.utf8.count <= 31, label.utf8.allSatisfy({ (32..<127).contains($0) }),
                  !label.contains(":") else {
                throw MacHybridImage.Failure("This installer label cannot be written to the classic HFS menu.")
            }
        }
        let volume = try FileHandle(forReadingFrom: installer)
        defer { try? volume.close() }
        let size = try volume.seekToEnd()
        try volume.seek(toOffset: 1024)
        guard size > 2_000_000, size.isMultiple(of: 512),
              let signature = try volume.read(upToCount: 126), signature.count == 126,
              signature.prefix(2).elementsEqual("BD".utf8),
              !signature[124..<126].elementsEqual("H+".utf8),
              !signature[124..<126].elementsEqual("HX".utf8) else {
            throw MacHybridImage.Failure("Bootable optical export requires a single classic HFS installer volume.")
        }

        let fm = FileManager.default
        try fm.copyItem(at: donor, to: destination)
        do {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            let process = Process()
            let messages = Pipe()
            process.executableURL = tool
            process.arguments = [destination.path, release, language, installer.path]
            process.standardOutput = messages
            process.standardError = messages
            try process.run()
            let result = String(decoding: messages.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            process.waitUntilExit()
            guard process.terminationStatus == 0, let folder = UInt32(result), folder >= 16 else {
                throw MacHybridImage.Failure(result.isEmpty ? "The installer could not be staged on the optical copy." : result)
            }
            let output = try FileHandle(forUpdating: destination)
            defer { try? output.close() }
            let headers = [(start + 2) * 512, (start + count - 2) * 512]
            for offset in headers {
                try output.seek(toOffset: UInt64(offset))
                guard let magic = try output.read(upToCount: 2), magic.elementsEqual("BD".utf8) else {
                    throw MacHybridImage.Failure("The disposable donor copy has an invalid HFS directory block.")
                }
            }
            for offset in headers {
                try output.seek(toOffset: UInt64(offset + 100))
                let field = Data((0..<4).map { UInt8(truncatingIfNeeded: folder >> (24 - $0 * 8)) })
                try output.write(contentsOf: field)
            }
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }
}
