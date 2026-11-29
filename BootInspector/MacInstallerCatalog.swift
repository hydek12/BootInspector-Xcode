import SwiftUI

nonisolated struct MacInstallerCatalog: Identifiable {
    struct Entry: Identifiable {
        let release: String
        let language: String
        let folder: URL
        let media: [URL]
        var id: URL { folder }
    }

    let root: URL
    let entries: [Entry]
    var id: URL { root }

    static func scan(_ root: URL) throws -> Self {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        func children(_ folder: URL) throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                       options: [.skipsHiddenFiles]).sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
        }
        func folders(_ folder: URL) throws -> [URL] {
            try children(folder).filter {
                let values = try $0.resourceValues(forKeys: keys)
                return values.isDirectory == true && values.isSymbolicLink != true
            }
        }
        func media(_ folder: URL) throws -> [URL] {
            try children(folder).flatMap { file -> [URL] in
                let values = try file.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true else { return [] }
                if values.isDirectory == true { return try media(file) }
                return values.isRegularFile == true && (values.fileSize ?? 0) > 0 ? [file] : []
            }
        }
        func releases(_ folder: URL) throws -> [Entry] {
            try folders(folder).flatMap { child -> [Entry] in
                let name = child.lastPathComponent
                if name.range(of: #"^(Mac OS )?[0-9]+\.[0-9]+"#, options: .regularExpression) != nil {
                    return try releases(child)
                }
                let files = try media(child)
                guard !files.isEmpty else { return [] }
                let language = if let separator = name.firstIndex(of: "-"),
                                  name[..<separator].allSatisfy({ $0.isASCII && $0.isUppercase }) {
                    String(name[name.index(after: separator)...])
                } else {
                    name
                }
                return [Entry(release: folder.lastPathComponent, language: language, folder: child, media: files)]
            }
        }

        let scope = root.startAccessingSecurityScopedResource()
        defer { if scope { root.stopAccessingSecurityScopedResource() } }
        let releaseRoot = root.lastPathComponent == "Releases" ? root : root.appendingPathComponent("Releases")
        let releaseFolders: [URL]
        do {
            releaseFolders = try folders(releaseRoot)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [
                NSLocalizedDescriptionKey: "Choose the mounted anthology disc or its Releases folder. If the disc is missing, use Mount Disc Image first."
            ])
        }
        let entries = try releaseFolders.flatMap { folder -> [Entry] in
            guard folder.lastPathComponent.range(of: #"^(Mac OS )?[0-9]+\.[0-9]+"#,
                                                 options: .regularExpression) != nil else { return [] }
            return try releases(folder)
        }
        guard !entries.isEmpty else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "No installer media was found in the selected anthology folder."])
        }
        return Self(root: root, entries: entries)
    }
}

struct MacInstallerCatalogView: View {
    let catalog: MacInstallerCatalog
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<URL> = []
    @State private var error: String?
    @State private var exporting = false
    @State private var exportStatus: String?

    private var releases: [String] {
        Array(Set(catalog.entries.map(\.release))).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Anthology Installers").font(.headline)
            Text("Prepare installer media, or build a bootable optical copy using a compatible Mac CD as a donor.")
                .foregroundStyle(.secondary)
            List {
                ForEach(releases, id: \.self) { release in
                    DisclosureGroup(release) {
                        ForEach(catalog.entries.filter { $0.release == release }) { entry in
                            Toggle(isOn: Binding(
                                get: { selection.contains(entry.id) },
                                set: { selected in
                                    if selected { selection.insert(entry.id) }
                                    else { selection.remove(entry.id) }
                                }
                            )) {
                                Text(entry.language)
                                Text("\(entry.media.count) media files").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .disabled(exporting)
            if let error { Text(error).foregroundStyle(.red) }
            if let exportStatus { Text(exportStatus).foregroundStyle(.secondary) }
            HStack {
                Menu("Selection") {
                    Button("Select All") { selection = Set(catalog.entries.map(\.id)) }
                    Button("Clear Selection") { selection.removeAll() }
                        .disabled(selection.isEmpty)
                }
                Spacer()
                Menu("Export…") {
                    Button("Prepare Installer Media") { export() }
                    Button("Build Bootable Optical Image") { export(optical: true) }
                        .disabled(MacInstallerOpticalImage.stagingTool == nil || selection.count != 1
                                  || catalog.entries.first { selection.contains($0.id) }?.media.count != 1)
                }
                .disabled(selection.isEmpty)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .disabled(exporting)
        }
        .onChange(of: selection) {
            error = nil
            exportStatus = nil
        }
        .interactiveDismissDisabled(exporting)
        .padding()
        .frame(minWidth: 640, minHeight: 400)
    }

    private func export(optical: Bool = false) {
        guard !exporting else { return }
        let selected = catalog.entries.filter { selection.contains($0.id) }
        let root = catalog.root
        exporting = true
        error = nil
        exportStatus = nil
        Task {
            var scratch: URL?
            var mount: MacInstallerMount?
            defer {
                var canRemoveScratch = true
                if let mount {
                    do { try mount.eject() }
                    catch {
                        canRemoveScratch = false
                        let message = "Couldn’t eject the temporary installer volume. Eject it in Finder."
                        self.error = self.error.map { "\($0) \(message)" } ?? message
                    }
                }
                if canRemoveScratch, let scratch { try? FileManager.default.removeItem(at: scratch) }
                exporting = false
            }
            do {
                let prepared: URL?
                var mountedInstaller: URL?
                if optical, let entry = selected.first {
                    exportStatus = "Preparing the selected installer…"
                    let work = FileManager.default.temporaryDirectory
                        .appendingPathComponent("BootInspector-installer-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
                    scratch = work
                    let input = try await Task.detached {
                        try ClassicInstallerMedia.prepareOpticalInput(entry, root: root, in: work)
                    }.value
                    prepared = input.image
                    if try await Task.detached(operation: {
                        try ClassicInstallerMedia.hasHFSPlusVolume(input.image)
                    }).value {
                        exportStatus = "Mounting the HFS+ installer read-only…"
                        let currentMount = try await MacInstallerMount.open(input.image, expectedName: input.volumeName)
                        mount = currentMount
                        let folder = currentMount.installerFolder
                        do {
                            _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                            mountedInstaller = folder
                        } catch let failure as CocoaError where failure.code == .fileReadNoSuchFile || failure.code == .fileNoSuchFile {
                            throw MacHybridImage.Failure("The mounted installer does not contain a Software Installers folder.")
                        } catch {
                            exportStatus = "Grant access to the mounted installer folder."
                            let picker = NSOpenPanel()
                            picker.canChooseFiles = false
                            picker.canChooseDirectories = true
                            picker.directoryURL = currentMount.volume
                            picker.title = "Allow Access to Installer Files"
                            picker.prompt = "Use Software Installers"
                            picker.message = "BootInspector mounted this installer read-only. Select its Software Installers folder to continue."
                            guard let selectedFolder = await choose(picker) else { exportStatus = "Export canceled."; return }
                            guard selectedFolder.standardizedFileURL.path == folder.standardizedFileURL.path else {
                                throw MacInstallerOpticalImage.Failure.wrongMountedFolder
                            }
                            mountedInstaller = selectedFolder
                        }
                    }
                } else {
                    prepared = nil
                }

                let donor: URL?
                if optical {
                    exportStatus = "Choose a bootable donor image."
                    let picker = NSOpenPanel()
                    picker.title = "Choose Bootable Donor Image"
                    picker.prompt = "Use Donor Image"
                    picker.message = "Choose a classic HFS optical image that already boots in your target Mac emulator."
                    guard let url = await choose(picker) else { exportStatus = "Export canceled."; return }
                    donor = url
                } else {
                    donor = nil
                }

                exportStatus = "Choose where to save the prepared media."
                let panel = NSOpenPanel()
                panel.title = "Choose Export Folder"
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                panel.prompt = "Export Here"
                panel.message = donor.map { "Donor selected: \($0.lastPathComponent). Choose a folder to save the new optical image." }
                    ?? "Choose a folder to save the prepared installer media."
                guard let destination = await choose(panel) else { exportStatus = "Export canceled."; return }

                exportStatus = optical ? "Building the optical image…" : "Preparing installer media…"
                let mounted = mountedInstaller
                let output = try await Task.detached {
                    let sourceScope = root.startAccessingSecurityScopedResource()
                    let targetScope = destination.startAccessingSecurityScopedResource()
                    defer {
                        if sourceScope { root.stopAccessingSecurityScopedResource() }
                        if targetScope { destination.stopAccessingSecurityScopedResource() }
                    }
                    return try ClassicInstallerMedia.prepare(selected, in: destination, opticalDonor: donor,
                                                             mountedInstaller: mounted, preparedInstaller: prepared)
                }.value
                exportStatus = "Exported \(output.lastPathComponent)."
                NSWorkspace.shared.activateFileViewerSelecting([output])
            } catch {
                exportStatus = nil
                let subject = selected.count == 1 ? selected.first.map { "\($0.release) · \($0.language)" } : nil
                let message = error.localizedDescription
                self.error = subject.map { "Couldn’t export \($0). \(message)" } ?? message

            }
        }
    }

    private func choose(_ panel: NSOpenPanel) async -> URL? {
        await withCheckedContinuation { continuation in
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
        }
    }
}
