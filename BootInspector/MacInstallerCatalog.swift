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
        let entries = try folders(releaseRoot).flatMap { folder -> [Entry] in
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
    @State private var selection: URL?
    @State private var error: String?
    @State private var exporting = false

    private var selected: MacInstallerCatalog.Entry? {
        catalog.entries.first { $0.id == selection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Anthology Installers").font(.headline)
            Text("Choose a release and language to export its media for use in a compatible emulator.")
                .foregroundStyle(.secondary)
            Table(catalog.entries, selection: $selection) {
                TableColumn("Release", value: \.release)
                TableColumn("Language", value: \.language)
                TableColumn("Media files") { entry in Text(entry.media.count.formatted()) }
            }
            if let selected {
                Text(selected.media.map(\.lastPathComponent).joined(separator: ", "))
                    .font(.caption)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Export Media…", action: export).disabled(selected == nil || exporting)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(minWidth: 640, minHeight: 400)
    }

    private func export() {
        guard let selected else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(selected.release) - \(selected.language)"
        panel.prompt = "Export"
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
                try FileManager.default.copyItem(at: selected.folder, to: destination)
            }.result
            if case .failure(let failure) = result { error = failure.localizedDescription }
        }
    }
}
