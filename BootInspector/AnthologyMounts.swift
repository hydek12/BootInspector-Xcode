import AppKit

nonisolated struct AnthologyDisc {
    let mountedName: String

    init?(volumeID: String) {
        let id = volumeID.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard id.range(of: #"^MAC_OS_ANTHOLOGY__(99|00|01)_DISK_[1-9]$"#,
                       options: [.caseInsensitive, .regularExpression]) != nil else { return nil }
        let editionAndDisc = id.suffix(9)
        mountedName = "Mac OS Anthology '\(editionAndDisc.prefix(2)) Disk \(editionAndDisc.suffix(1))"
    }

    func matchesMount(_ volume: URL) -> Bool {
        let name = volume.lastPathComponent
        if name == mountedName { return true }
        let prefix = mountedName + " "
        guard name.hasPrefix(prefix) else { return false }
        let suffix = name.dropFirst(prefix.count)
        return !suffix.isEmpty && suffix.utf8.allSatisfy { (48...57).contains($0) }
    }
}

@MainActor
final class AnthologyMounts {
    static let shared = AnthologyMounts()
    private var owned: [URL: URL] = [:]
    private var pending: Task<Void, Never>?
    private var requestedSource: URL?
    private var activeSource: URL?

    var isMounting: Bool { pending != nil }

    func finishPendingMount() async {
        await pending?.value
    }

    func select(_ source: URL?) {
        activeSource = source
        for (image, volume) in owned where image != source {
            eject(image, volume: volume)
        }
    }

    func release() {
        select(nil)
    }

    func volume(for source: URL, disc: AnthologyDisc) -> URL? {
        let mounted = mountedVolumes()
        if let volume = owned[source], mounted.contains(volume) { return volume }
        owned.removeValue(forKey: source)
        return mounted.first { $0.lastPathComponent == disc.mountedName }
    }

    func mount(_ source: URL, disc: AnthologyDisc, reportError: @escaping @MainActor (String) -> Void) {
        if requestedSource == source || (owned[source] != nil && volume(for: source, disc: disc) != nil) { return }
        guard let mounter = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.DiskImageMounter") else {
            reportError("DiskImageMounter is unavailable. Open the image in Finder to mount the disc.")
            return
        }
        let earlierRequest = pending
        requestedSource = source
        pending = Task {
            await earlierRequest?.value
            defer {
                if requestedSource == source {
                    requestedSource = nil
                    pending = nil
                }
            }
            guard activeSource == source else { return }
            let existing = Set(mountedVolumes())
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            do {
                _ = try await NSWorkspace.shared.open([source], withApplicationAt: mounter, configuration: configuration)
                for _ in 0..<32 {
                    if let volume = mountedVolumes().first(where: {
                        !existing.contains($0) && disc.matchesMount($0)
                    }) {
                        owned[source] = volume
                        if activeSource != source { eject(source, volume: volume) }
                        return
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
                if activeSource == source, volume(for: source, disc: disc) == nil {
                    reportError("The anthology volume did not appear. Use Mount Disc Image to retry.")
                }
            } catch {
                if activeSource == source { reportError(error.localizedDescription) }
            }
        }
    }

    private func mountedVolumes() -> [URL] {
        FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []
    }

    private func eject(_ source: URL, volume: URL) {
        guard mountedVolumes().contains(volume) else {
            owned.removeValue(forKey: source)
            return
        }
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
            owned.removeValue(forKey: source)
        } catch {
            NSLog("BootInspector could not eject %@: %@", volume.path, error.localizedDescription)
        }
    }
}
