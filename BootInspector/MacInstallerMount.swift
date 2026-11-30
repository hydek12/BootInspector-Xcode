import AppKit

/// Tracks only the read-only installer volume opened for this export.
@MainActor
struct MacInstallerMount {
    let volume: URL

    var installerFolder: URL { volume.appendingPathComponent("Software Installers", isDirectory: true) }

    func installerFolder(granted selection: URL, exporting folder: URL? = nil) -> URL? {
        let folder = folder ?? installerFolder
        let selectedPath = selection.standardizedFileURL.path
        if selectedPath == volume.standardizedFileURL.path {
            return selection.path == folder.path ? selection : selection.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        }
        if selectedPath == folder.standardizedFileURL.path { return selection }
        return nil
    }

    func exportFolder(for entry: MacInstallerCatalog.Entry) -> URL {
        switch (entry.release, entry.language) {
        case ("Mac OS 8.5", "US English"):
            return volume
        case ("Mac OS 9.1", "German"):
            return volume.appendingPathComponent("Mac OS 9.1", isDirectory: true)
        default:
            return installerFolder
        }
    }

    static func open(_ image: URL, expectedName: String?) async throws -> Self {
        guard let mounter = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.DiskImageMounter") else {
            throw MacHybridImage.Failure("macOS DiskImageMounter is unavailable.")
        }
        try Task.checkCancellation()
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
            // Once DiskImageMounter has the request, wait for the volume even
            // if the export was canceled so its owner can still eject it.
            await Task.detached { try? await Task.sleep(for: .milliseconds(250)) }.value
        }
        throw MacHybridImage.Failure("macOS did not mount the temporary installer image. Check DiskImageMounter for an error, then try again.")
    }

    private static let recoveryKey = "BootInspector.temporaryInstallerMount"

    func remember(scratch: URL) {
        guard let uuid = try? volume.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString else { return }
        UserDefaults.standard.set(["path": volume.path, "uuid": uuid, "scratch": scratch.path],
                                  forKey: Self.recoveryKey)
    }

    func eject() throws {
        if Self.volumes().contains(where: { $0.path == volume.path }) {
            try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
        }
        if UserDefaults.standard.dictionary(forKey: Self.recoveryKey)?["path"] as? String == volume.path {
            UserDefaults.standard.removeObject(forKey: Self.recoveryKey)
        }
    }

    static func recoverInterruptedExport() {
        guard let record = UserDefaults.standard.dictionary(forKey: recoveryKey),
              let path = record["path"] as? String, let uuid = record["uuid"] as? String,
              let scratchPath = record["scratch"] as? String else { return }
        if let mounted = volumes().first(where: { $0.path == path }) {
            guard (try? mounted.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) == uuid else {
                UserDefaults.standard.removeObject(forKey: recoveryKey)
                return
            }
            do { try Self(volume: mounted).eject() }
            catch { return }
        }
        let scratch = URL(fileURLWithPath: scratchPath, isDirectory: true).standardizedFileURL
        let temp = FileManager.default.temporaryDirectory.standardizedFileURL
        if scratch.deletingLastPathComponent().path == temp.path,
           scratch.lastPathComponent.hasPrefix("BootInspector-installer-") {
            try? FileManager.default.removeItem(at: scratch)
        }
        UserDefaults.standard.removeObject(forKey: recoveryKey)
    }

    private static func volumes() -> [URL] {
        FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []
    }
}

@MainActor
final class MacInstallerExportSession {
    static let shared = MacInstallerExportSession()
    var task: Task<Void, Never>?
    var dismissCatalog: (() -> Void)?
    private var panel: NSOpenPanel?
    private var selection: CheckedContinuation<URL?, Never>?
    private var visibilityCheck: Task<Void, Never>?

    func choose(_ panel: NSOpenPanel) async -> URL? {
        guard !Task.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            self.panel = panel
            selection = continuation
            panel.begin { response in
                guard self.panel === panel else { return }
                self.finishSelection(response == .OK ? panel.url : nil)
            }
            visibilityCheck = Task {
                var wasVisible = panel.isVisible
                while !Task.isCancelled, self.panel === panel {
                    if wasVisible && !panel.isVisible {
                        // Let an ordinary OK or Cancel callback take priority.
                        try? await Task.sleep(for: .milliseconds(250))
                        if !Task.isCancelled, self.panel === panel, !panel.isVisible {
                            self.finishSelection(nil)
                            return
                        }
                    }
                    wasVisible = wasVisible || panel.isVisible
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
    }

    private func finishSelection(_ url: URL?) {
        visibilityCheck?.cancel()
        visibilityCheck = nil
        let continuation = selection
        selection = nil
        panel = nil
        continuation?.resume(returning: url)
    }

    func finishBeforeQuit() async {
        if let task {
            task.cancel()
            if let openPanel = panel {
                // AppKit can close the panel during termination without calling
                // its completion handler. Resolve the selection ourselves.
                finishSelection(nil)
                openPanel.cancel(nil)
            }
            await task.value
        }
        if let dismissCatalog {
            dismissCatalog()
            for _ in 0..<12 where NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}
