import SwiftUI
import UniformTypeIdentifiers

nonisolated struct MacInstallerCatalog: Identifiable {
    struct Entry: Identifiable {
        let release: String
        let language: String
        let folder: URL
        let media: [URL]
        var id: URL { folder }
        var isUpdateOnly: Bool {
            release.range(of: #"\b(updates?|updater|patch)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        var canBuildOptical: Bool { !isUpdateOnly && media.count == 1 }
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
    @State private var includeUpdates = false

    private var canBuildOptical: Bool {
        selection.count == 1 && catalog.entries.first { selection.contains($0.id) }?.canBuildOptical == true
            && MacInstallerOpticalImage.stagingTool != nil
    }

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
                                Text(entry.isUpdateOnly ? "Update only" : "\(entry.media.count) media files")
                                    .foregroundStyle(.secondary)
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
                        .disabled(!canBuildOptical)
                    Toggle("Include Updates from This Installer", isOn: $includeUpdates)
                        .disabled(!canBuildOptical)
                }
                .disabled(selection.isEmpty)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .disabled(exporting)
        }
        .onChange(of: selection) {
            error = nil
            exportStatus = nil
            includeUpdates = false
        }
        .onAppear { MacInstallerExportSession.shared.dismissCatalog = { dismiss() } }
        .onDisappear { MacInstallerExportSession.shared.dismissCatalog = nil }
        .interactiveDismissDisabled(exporting)
        .padding()
        .frame(minWidth: 640, minHeight: 400)
    }

    private func export(optical: Bool = false) {
        guard !exporting else { return }
        let selected = catalog.entries.filter { selection.contains($0.id) }
        let root = catalog.root
        let updates = optical && includeUpdates
        exporting = true
        error = nil
        exportStatus = nil
        let session = MacInstallerExportSession.shared
        session.task = Task {
            var scratch: URL?
            var mount: MacInstallerMount?
            var installerScope: URL?
            defer {
                installerScope?.stopAccessingSecurityScopedResource()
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
                session.task = nil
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
                        currentMount.remember(scratch: work)
                        try Task.checkCancellation()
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
                            picker.directoryURL = folder
                            picker.title = "Allow Access to Installer Files"
                            picker.prompt = "Allow and Continue"
                            picker.message = "Click Allow and Continue in Software Installers, or select the temporary installer volume itself."
                            while true {
                                guard let grant = await session.choose(picker) else { exportStatus = "Export canceled."; return }
                                if let selectedFolder = currentMount.installerFolder(granted: grant) {
                                    if grant.startAccessingSecurityScopedResource() { installerScope = grant }
                                    _ = try FileManager.default.contentsOfDirectory(atPath: selectedFolder.path)
                                    mountedInstaller = selectedFolder
                                    break
                                }
                                picker.directoryURL = folder
                                picker.message = "That folder is outside the temporary installer volume. Choose Software Installers or the temporary volume."
                            }
                        }
                    }
                } else {
                    prepared = nil
                }

                let donor: URL?
                if optical {
                    exportStatus = "Choose a bootable donor image."
                    let picker = NSOpenPanel()
                    picker.canChooseFiles = true
                    picker.canChooseDirectories = false
                    picker.allowedContentTypes = [.item]
                    picker.title = "Choose Bootable Donor Image"
                    picker.prompt = "Use Donor Image"
                    picker.message = "Select the original optical image file, such as a .toast, .iso, or .cdr. If it’s on an external drive, open that drive in the sidebar."
                    if let path = UserDefaults.standard.string(forKey: "lastOpticalDonorDirectory") {
                        picker.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
                    }
                    guard let url = await session.choose(picker) else { exportStatus = "Export canceled."; return }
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
                guard let destination = await session.choose(panel) else { exportStatus = "Export canceled."; return }

                exportStatus = optical ? "Building the optical image…" : "Preparing installer media…"
                let mounted = mountedInstaller
                let worker = Task.detached {
                    let sourceScope = root.startAccessingSecurityScopedResource()
                    let targetScope = destination.startAccessingSecurityScopedResource()
                    defer {
                        if sourceScope { root.stopAccessingSecurityScopedResource() }
                        if targetScope { destination.stopAccessingSecurityScopedResource() }
                    }
                    return try ClassicInstallerMedia.prepare(selected, in: destination, opticalDonor: donor,
                                                             mountedInstaller: mounted, preparedInstaller: prepared,
                                                             includeUpdates: updates)
                }
                let output = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                if let donor {
                    UserDefaults.standard.set(donor.deletingLastPathComponent().path, forKey: "lastOpticalDonorDirectory")
                }
                exportStatus = "Exported \(output.lastPathComponent)."
                NSWorkspace.shared.activateFileViewerSelecting([output])
            } catch is CancellationError {
                exportStatus = "Export canceled."
            } catch {
                exportStatus = nil
                let subject = selected.count == 1 ? selected.first.map { "\($0.release) · \($0.language)" } : nil
                let message = error.localizedDescription
                self.error = subject.map { "Couldn’t export \($0). \(message)" } ?? message

            }
        }
    }
}
