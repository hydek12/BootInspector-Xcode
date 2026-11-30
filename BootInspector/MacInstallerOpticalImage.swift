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
                "Choose the installer folder on the mounted HFS+ volume."
            case .writableVolume:
                "The installer volume is mounted read-write. Eject it and mount the prepared disk image read-only before selecting its Software Installers folder."
            }
        }
    }

    static func requiresPowerPC(_ release: String) -> Bool {
        let label = release.hasPrefix("Mac OS ") ? release.dropFirst("Mac OS ".count) : release[...]
        let numbers = label.split(separator: ".", maxSplits: 2)
        guard numbers.count >= 2, let major = Int(numbers[0]),
              let minor = Int(numbers[1].prefix(while: { $0.isASCII && $0.isNumber })) else { return false }
        return major > 8 || (major == 8 && minor >= 5)
    }

    // The partition map is in 512-byte blocks even when the optical
    // image ends between two 2,048-byte sectors.
    static func donorLayout(_ donor: URL, release: String? = nil) throws -> (start: UInt64, length: UInt64, outputSize: UInt64) {
        let source = try FileHandle(forReadingFrom: donor)
        defer { try? source.close() }
        let bytes = try source.seekToEnd()
        let mapBlock = 512
        let report = try DiskImageInspector.inspect(url: donor)
        let partitions = report.partitions.filter { $0.type == "Apple_HFS" || $0.type == "Apple_HFSX" }
        guard bytes.isMultiple(of: UInt64(mapBlock)), report.hasDriverDescriptorMap, report.apmBlockStride == mapBlock,
              partitions.count == 1, let partition = partitions.first, partition.type == "Apple_HFS",
              partition.hasVerifiedBootFiles || partition.startup68K != nil,
              partition.blockCount >= 5, partition.byteOffset + partition.byteSize <= bytes else {
            throw MacHybridImage.Failure("Choose a boot-tested classic HFS optical donor with an Apple Partition Map.")
        }
        if let release, requiresPowerPC(release), !partition.hasVerifiedBootFiles {
            throw MacHybridImage.Failure("\(release) requires a PowerPC startup system. Choose a donor with verified classic Mac PowerPC boot files.")
        }
        try source.seek(toOffset: UInt64(partition.id * mapBlock))
        guard let entry = try source.read(upToCount: mapBlock),
              let dataStart = entry.readUInt32BE(at: 80),
              let dataCount = entry.readUInt32BE(at: 84),
              dataCount == 0 || (UInt64(dataStart) + UInt64(dataCount) <= UInt64(partition.blockCount)) else {
            throw MacHybridImage.Failure("The optical donor has an invalid HFS partition.")
        }
        let start = partition.byteOffset + (dataCount == 0 ? 0 : UInt64(dataStart) * UInt64(mapBlock))
        let length = dataCount == 0 ? partition.byteSize : UInt64(dataCount) * UInt64(mapBlock)
        guard length >= UInt64(5 * mapBlock) else {
            throw MacHybridImage.Failure("The optical donor HFS partition is too small.")
        }
        try source.seek(toOffset: start + 1024)
        guard let header = try source.read(upToCount: 126), header.count == 126,
              header.prefix(2).elementsEqual("BD".utf8), !ClassicInstallerMedia.isHFSPlusHeader(header) else {
            throw MacHybridImage.Failure("Choose an optical donor with an HFS Standard startup volume.")
        }
        let opticalSector: UInt64 = 2048
        let outputSize = ((bytes + opticalSector - 1) / opticalSector) * opticalSector
        return (start, length, outputSize)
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
        let layout = try donorLayout(donor, release: release)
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
            guard values.isDirectory == true else {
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
            let output = try FileHandle(forUpdating: stagedDonor)
            defer { try? output.close() }
            if try output.seekToEnd() != layout.outputSize {
                try output.truncate(atOffset: layout.outputSize)
            }

            let process = Process()
            let messages = Pipe()
            process.executableURL = tool
            process.arguments = [stagedDonor.path, release, language, stagedInstaller.path,
                                 includeUpdates ? "separate-updates" : "omit-updates"]
            if let mountedInstaller, mountedInstaller.lastPathComponent != "Software Installers" {
                process.arguments?.append("preserve-installer-layout")
            }
            process.standardOutput = messages
            process.standardError = messages
            try process.run()
            let result = String(decoding: messages.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationStatus == 0, let folder = UInt32(result), folder >= 16 else {
                if result.localizedCaseInsensitiveContains("volume full") || result.localizedCaseInsensitiveContains("disk full") {
                    throw MacHybridImage.Failure("The donor’s HFS volume ran out of space. Choose a bootable donor with more free space or use Prepare Installer Media.")
                }
                throw MacHybridImage.Failure(result.isEmpty ? "The HFS staging helper exited before it could copy the installer." : result)
            }
            let headers = [layout.start + 1024, layout.start + layout.length - 1024]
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
