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
    @State private var needsMountedInstaller = false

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
            if let error { Text(error).foregroundStyle(.red) }
            if needsMountedInstaller {
                Button("Build from Mounted Installer…") { export(optical: true, useMountedInstaller: true) }
                    .disabled(exporting || selection.count != 1)
            }
            HStack {
                Button("Select All") { selection = Set(catalog.entries.map(\.id)) }
                Button("Clear Selection") { selection.removeAll() }
                Spacer()
                Button("Prepare Selected Media…") { export() }.disabled(selection.isEmpty)
                Button("Build Bootable Optical Copy…") { export(optical: true) }
                    .disabled(MacInstallerOpticalImage.stagingTool == nil || selection.count != 1
                              || catalog.entries.first { selection.contains($0.id) }?.media.count != 1)
                    .help("Requires the classic HFS staging helper and a single-volume installer")
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .disabled(exporting)
        }
        .onChange(of: selection) {
            error = nil
            needsMountedInstaller = false
        }
        .interactiveDismissDisabled(exporting)
        .padding()
        .frame(minWidth: 640, minHeight: 400)
    }

    private func export(optical: Bool = false, useMountedInstaller: Bool = false) {
        let selected = catalog.entries.filter { selection.contains($0.id) }
        let mounted: URL?
        if useMountedInstaller {
            let picker = NSOpenPanel()
            picker.canChooseFiles = false
            picker.canChooseDirectories = true
            picker.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
            picker.prompt = "Choose Software Installers"
            picker.message = "Choose the Software Installers folder on the mounted, read-only image for this selection."
            guard picker.runModal() == .OK, let folder = picker.url else { return }
            mounted = folder
        } else {
            mounted = nil
        }
        let donor: URL?
        if optical {
            let picker = NSOpenPanel()
            picker.prompt = "Choose Donor"
            picker.message = "Choose a classic HFS optical image that already boots in your target Mac emulator."
            guard picker.runModal() == .OK, let url = picker.url else { return }
            donor = url
        } else {
            donor = nil
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Prepare Media"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let root = catalog.root
        exporting = true
        error = nil
        Task {
            defer { exporting = false }
            let result = await Task.detached {
                let sourceScope = root.startAccessingSecurityScopedResource()
                let targetScope = destination.startAccessingSecurityScopedResource()
                defer {
                    if sourceScope { root.stopAccessingSecurityScopedResource() }
                    if targetScope { destination.stopAccessingSecurityScopedResource() }
                }
                return try ClassicInstallerMedia.prepare(selected, in: destination, opticalDonor: donor, mountedInstaller: mounted)
            }.result
            switch result {
            case .success(let output): NSWorkspace.shared.activateFileViewerSelecting([output])
            case .failure(let failure):
                let subject = selected.count == 1 ? selected.first.map { "\($0.release) · \($0.language)" } : nil
                let message = failure.localizedDescription
                error = subject.map { "Couldn’t export \($0). \(message)" } ?? message
                if let opticalFailure = failure as? MacInstallerOpticalImage.Failure,
                   case .mountedInstallerRequired = opticalFailure {
                    needsMountedInstaller = true
                }
            }
        }
    }
}
