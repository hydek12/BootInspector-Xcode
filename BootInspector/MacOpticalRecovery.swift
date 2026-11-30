import Foundation

nonisolated enum MacOpticalRecovery {
    static func startupFolder(in partition: PartitionRecord) -> MacBootCatalog.Folder? {
        guard partition.hfsStatus?.hasPrefix("HFS+ ·") == true else { return nil }
        switch partition.bootFinding {
        case .verified(let folder): return validName(folder.name) ? folder : nil
        case .missingBlessing(let folders), .staleBlessing(let folders):
            guard folders.count == 1, let folder = folders.first, validName(folder.name) else { return nil }
            return folder
        default: return nil
        }
    }

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    static func prepareSource(_ source: URL, partitionID: Int, folder: MacBootCatalog.Folder, to volume: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let report = try DiskImageInspector.inspect(url: source)
        guard report.hasApplePartitionMap, let partition = report.partitions.first(where: { $0.id == partitionID }),
              startupFolder(in: partition) == folder else {
            throw MacHybridImage.Failure("The source no longer has the selected unwrapped HFS+ startup folder.")
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try Data().write(to: volume, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: volume)
        defer { try? output.close() }
        try input.seek(toOffset: partition.byteOffset)
        try transfer(input, to: output, count: partition.byteSize)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: volume.path)
    }

    static func build(donor: URL, mountedSystem: URL, destination: URL, in work: URL) throws {
        guard let stagingTool = MacInstallerOpticalImage.stagingTool else {
            throw MacHybridImage.Failure("This build is missing the classic HFS staging helper.")
        }
        let scoped = [donor, mountedSystem, destination].filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else {
            throw MacHybridImage.Failure("Choose a new image filename.")
        }
        guard try mountedSystem.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly == true else {
            throw MacHybridImage.Failure("The source volume must be mounted read-only.")
        }
        let report = try DiskImageInspector.inspect(url: donor)
        guard report.partitions.contains(where: { $0.type == "Apple_Driver43_CD" || $0.type == "Apple_Driver_ATAPI" }),
              report.partitions.contains(where: {
                  $0.hasVerifiedBootFiles && $0.hfsStatus?.hasPrefix("HFS Standard ·") == true &&
                      $0.bootFinding == .verified(.init(id: $0.blessedFolderID ?? 0, name: "System Folder"))
              }) else {
            throw MacHybridImage.Failure("Choose a boot-tested HFS Standard optical donor with a classic PowerPC System Folder.")
        }
        let layout = try MacInstallerOpticalImage.donorLayout(donor)
        let staged = work.appendingPathComponent("recovered.iso")
        let rawVolume = work.appendingPathComponent("donor.hfs")
        let system = work.appendingPathComponent("startup-folder", isDirectory: true)
        try files.copyItem(at: donor, to: staged)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        try files.copyItem(at: mountedSystem, to: system)
        try Data().write(to: rawVolume, options: .withoutOverwriting)
        do {
            let input = try FileHandle(forReadingFrom: staged)
            defer { try? input.close() }
            let volume = try FileHandle(forWritingTo: rawVolume)
            defer { try? volume.close() }
            try input.seek(toOffset: layout.start)
            try transfer(input, to: volume, count: layout.length)
        }

        let process = Process()
        let pipe = Pipe()
        process.executableURL = stagingTool
        process.arguments = ["recover-system-folder", rawVolume.path, system.path]
        process.standardOutput = pipe
        process.standardError = pipe
        try Task.checkCancellation()
        try process.run()
        let result = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0, let folderID = UInt32(result), folderID >= 16 else {
            throw MacHybridImage.Failure(result.isEmpty ? "Couldn’t copy the System Folder into the donor." : result)
        }
        do {
            let volume = try FileHandle(forUpdating: rawVolume)
            defer { try? volume.close() }
            let folder = [folderID.bigEndian].withUnsafeBytes { Data($0) }
            for offset in [UInt64(1024), layout.length - 1024] {
                try volume.seek(toOffset: offset)
                guard try volume.read(upToCount: 2)?.elementsEqual("BD".utf8) == true else {
                    throw MacHybridImage.Failure("The donor copy has an invalid HFS directory block.")
                }
                for field in [92, 104] {
                    try volume.seek(toOffset: offset + UInt64(field))
                    try volume.write(contentsOf: folder)
                }
            }
            let output = try FileHandle(forUpdating: staged)
            defer { try? output.close() }
            try output.seek(toOffset: layout.start)
            try volume.seek(toOffset: 0)
            try transfer(volume, to: output, count: layout.length)
            try output.truncate(atOffset: layout.outputSize)
        }
        let verified = try DiskImageInspector.inspect(url: staged)
        guard verified.partitions.contains(where: { $0.bootFinding == .verified(.init(id: folderID, name: "System Folder")) }) else {
            throw MacHybridImage.Failure("The exported System Folder failed the PowerPC boot-file checks.")
        }
        try Task.checkCancellation()
        try files.moveItem(at: staged, to: destination)
    }

    private static func transfer(_ input: FileHandle, to output: FileHandle, count: UInt64) throws {
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: Int(min(remaining, 1_048_576))), !chunk.isEmpty else {
                throw MacHybridImage.Failure("A source partition ended before the expected length.")
            }
            try output.write(contentsOf: chunk)
            remaining -= UInt64(chunk.count)
        }
    }
}
