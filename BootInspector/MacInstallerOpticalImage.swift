import Foundation

nonisolated enum MacInstallerOpticalImage {
    static var stagingTool: URL? {
        guard let tool = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("stage-classic-installer-menu"),
              FileManager.default.isExecutableFile(atPath: tool.path) else { return nil }
        return tool
    }

    enum Failure: LocalizedError {
        case mountedInstallerRequired, wrongMountedFolder, writableVolume
        var errorDescription: String? {
            switch self {
            case .mountedInstallerRequired:
                "The selected HFS+ installer files were unavailable. Retry the optical export and grant access to the temporary installer volume if macOS asks."
            case .wrongMountedFolder:
                "Choose the Software Installers folder on the mounted HFS+ installer volume."
            case .writableVolume:
                "The installer volume is mounted read-write. Eject it and mount the prepared disk image read-only before selecting its Software Installers folder."
            }
        }
    }

    static func build(donor: URL, installer: URL, release: String, language: String, destination: URL,
                      mountedInstaller: URL? = nil, includeUpdates: Bool = false) throws {
        guard let tool = stagingTool else {
            throw MacHybridImage.Failure("This build is missing the classic HFS staging helper.")
        }
        let scoped = donor.startAccessingSecurityScopedResource()
        let mountedScope = mountedInstaller?.startAccessingSecurityScopedResource() ?? false
        defer {
            if scoped { donor.stopAccessingSecurityScopedResource() }
            if mountedScope { mountedInstaller?.stopAccessingSecurityScopedResource() }
        }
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
              let signature = try volume.read(upToCount: 126), signature.count == 126 else {
            throw MacHybridImage.Failure("The selected media is not a single Macintosh installer volume. Prepare it separately for its original media type.")
        }
        let extended = ClassicInstallerMedia.isHFSPlusHeader(signature)
        let input: URL
        if extended {
            guard let mountedInstaller else { throw Failure.mountedInstallerRequired }
            let values = try mountedInstaller.resourceValues(forKeys: [.isDirectoryKey, .volumeIsReadOnlyKey])
            guard mountedInstaller.lastPathComponent == "Software Installers", values.isDirectory == true else {
                throw Failure.wrongMountedFolder
            }
            guard values.volumeIsReadOnly == true else { throw Failure.writableVolume }
            input = mountedInstaller
        } else {
            guard signature.prefix(2).elementsEqual("BD".utf8) else {
                throw MacHybridImage.Failure("The selected image has no supported HFS volume header.")
            }
            input = installer
        }

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("BootInspector-optical-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: work) }
        let stagedDonor = work.appendingPathComponent("optical.iso")
        let stagedInstaller = work.appendingPathComponent("installer")
        try fm.copyItem(at: donor, to: stagedDonor)
        try fm.copyItem(at: input, to: stagedInstaller)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagedDonor.path)
        do {
            let process = Process()
            let messages = Pipe()
            process.executableURL = tool
            process.arguments = [stagedDonor.path, release, language, stagedInstaller.path,
                                 includeUpdates ? "separate-updates" : "omit-updates"]
            process.standardOutput = messages
            process.standardError = messages
            try process.run()
            let result = String(decoding: messages.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationStatus == 0, let folder = UInt32(result), folder >= 16 else {
                if result.localizedCaseInsensitiveContains("volume full") || result.localizedCaseInsensitiveContains("disk full") {
                    throw MacHybridImage.Failure("The donor’s HFS volume ran out of space. Choose a bootable donor with more free space, or use the Software Installers folder for an HFS+ volume.")
                }
                throw MacHybridImage.Failure(result.isEmpty ? "The HFS staging helper exited before it could copy the installer." : result)
            }
            let output = try FileHandle(forUpdating: stagedDonor)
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
        }
        try fm.moveItem(at: stagedDonor, to: destination)
    }
}
