import AppKit

/// Tracks only the read-only installer volume opened for this export.
@MainActor
struct MacInstallerMount {
    let volume: URL

    var installerFolder: URL { volume.appendingPathComponent("Software Installers", isDirectory: true) }

    static func open(_ image: URL, expectedName: String?) async throws -> Self {
        guard let mounter = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.DiskImageMounter") else {
            throw MacHybridImage.Failure("macOS DiskImageMounter is unavailable.")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        let previous = Set(volumes())
        _ = try await NSWorkspace.shared.open([image], withApplicationAt: mounter, configuration: configuration)
        for _ in 0..<48 {
            let added = volumes().filter { !previous.contains($0) }
            let matches = added.filter { candidate in
                guard let expectedName else { return added.count == 1 }
                let name = candidate.lastPathComponent
                return name == expectedName || name.hasPrefix(expectedName + " ")
            }
            if matches.count == 1, let candidate = matches.first {
                let values = try candidate.resourceValues(forKeys: [.volumeIsReadOnlyKey])
                guard values.volumeIsReadOnly == true else {
                    try? NSWorkspace.shared.unmountAndEjectDevice(at: candidate)
                    throw MacHybridImage.Failure("macOS mounted the temporary installer read-write. BootInspector requires a read-only mount.")
                }
                return Self(volume: candidate)
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw MacHybridImage.Failure("macOS did not mount the temporary installer image. Check DiskImageMounter for an error, then try again.")
    }

    func eject() throws {
        try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
    }

    private static func volumes() -> [URL] {
        FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []
    }
}
