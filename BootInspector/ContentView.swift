import SwiftUI
import Combine
import UniformTypeIdentifiers

// MARK: - Binary Data Helpers

extension Data {
    nonisolated func readUInt16BE(at offset: Int) -> UInt16? {
        guard offset >= 0, offset <= count - 2 else { return nil }
        return (UInt16(self[offset]) << 8) | UInt16(self[offset + 1])
    }

    nonisolated func readUInt32BE(at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        return (UInt32(self[offset]) << 24) |
               (UInt32(self[offset + 1]) << 16) |
               (UInt32(self[offset + 2]) << 8) |
               UInt32(self[offset + 3])
    }

    nonisolated func readASCII(at offset: Int, length: Int) -> String {
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else { return "" }
        let slice = self[offset..<(offset + length)]
        let trimmed = slice.prefix { $0 != 0 }
        return String(bytes: trimmed, encoding: .ascii)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

// MARK: - Inspection Models

nonisolated struct PartitionRecord: Identifiable {
    let id: Int              // APM partition number, or zero for a standalone volume
    let name: String
    let type: String
    let startBlock: UInt32
    let blockCount: UInt32
    let byteOffset: UInt64
    let byteSize: UInt64
    let hfsStatus: String?
    let blessedFolderID: UInt32?
    let bootFinding: MacBootCatalog.Finding?
    let startup68K: MacBootCatalog.Folder?

    var hasVerifiedBootFiles: Bool {
        if case .verified = bootFinding { return true }
        return false
    }
}

nonisolated struct ImageReport {
    let fileName: String
    let fileSize: UInt64
    let hasDriverDescriptorMap: Bool
    let blockSize: UInt16
    let hasApplePartitionMap: Bool
    let apmBlockStride: Int
    let hasISO9660: Bool
    let hasUDF: Bool
    let isoVolumeID: String
    let partitions: [PartitionRecord]
    let verdictTitle: String
    let verdictDetail: String
    let isBootablePPC: Bool
    let has68KBootFiles: Bool
    var hasRecognizedMacStartup: Bool { isBootablePPC || has68KBootFiles }
    let suggestedOpenBIOSCommand: String?
}

// MARK: - Binary Image Parser

nonisolated struct DiskImageInspector {
    static func inspect(url: URL) throws -> ImageReport {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        try handle.seek(toOffset: 0)

        // Read first 128 KB for header scanning
        let headerData = (try? handle.read(upToCount: 131_072)) ?? Data()

        // 1. Check Block 0 Driver Descriptor Map ("ER" = 0x4552)
        let ddmSig = headerData.readUInt16BE(at: 0)
        let hasDDM = (ddmSig == 0x4552)
        let ddmBlockSize = hasDDM ? (headerData.readUInt16BE(at: 2) ?? 512) : 512

        // 2. Check ISO-9660 Primary Volume Descriptor at offset 0x8000 (32768)
        let volumeOffset = [0x8000, 16 * 2352 + 16, 16 * 2352 + 24, 16 * 2448 + 16,
                            16 * 2448 + 24, 16 * 2336 + 8].first {
            headerData.readASCII(at: $0 + 1, length: 5) == "CD001"
        }
        let hasISO = volumeOffset != nil
        let hasUDF = (16..<32).contains { ["NSR02", "NSR03"].contains(headerData.readASCII(at: $0 * 2048 + 1, length: 5)) }
        let isoVolID = volumeOffset.map { headerData.readASCII(at: $0 + 40, length: 32) } ?? ""

        // 3. Detect Apple Partition Map ("PM" = 0x504D) at 512-byte or 2048-byte stride
        var apmStride = 0
        if headerData.readUInt16BE(at: 512) == 0x504D {
            apmStride = 512
        } else if headerData.readUInt16BE(at: 2048) == 0x504D {
            apmStride = 2048
        }

        var partitions: [PartitionRecord] = []
        let standaloneHFS = apmStride == 0 && DiscImageType.hasStandaloneHFSHeader(headerData, fileSize: fileSize)
        let hasAPM = apmStride > 0

        if hasAPM {
            let totalEntries = Int(headerData.readUInt32BE(at: apmStride + 4) ?? 1)
            let safeMax = min(totalEntries, 64)

            for entry in 0..<safeMax {
                let idx = entry + 1
                let entryOffset = idx * apmStride
                guard entryOffset + 136 <= headerData.count else { break }
                guard headerData.readUInt16BE(at: entryOffset) == 0x504D else { break }

                let pStartBlock = headerData.readUInt32BE(at: entryOffset + 8) ?? 0
                let pBlockCount = headerData.readUInt32BE(at: entryOffset + 12) ?? 0
                let pName = headerData.readASCII(at: entryOffset + 16, length: 32)
                let pType = headerData.readASCII(at: entryOffset + 48, length: 32)

                let byteOffset = UInt64(pStartBlock) * UInt64(apmStride)
                let byteSize = UInt64(pBlockCount) * UInt64(apmStride)

                var hfsStatus: String? = nil
                var blessedID: UInt32? = nil
                var bootFinding: MacBootCatalog.Finding?
                var startup68K: MacBootCatalog.Folder?

                if pType == "Apple_HFS" || pType == "Apple_HFSX" {
                    let result = inspectHFSPartition(handle: handle, partitionOffset: byteOffset, partitionSize: byteSize, fileSize: fileSize)
                    hfsStatus = result.summary
                    blessedID = result.blessedDirID
                    bootFinding = result.finding
                    startup68K = result.startup68K
                }

                partitions.append(PartitionRecord(
                    id: idx,
                    name: pName.isEmpty ? "(Unnamed)" : pName,
                    type: pType,
                    startBlock: pStartBlock,
                    blockCount: pBlockCount,
                    byteOffset: byteOffset,
                    byteSize: byteSize,
                    hfsStatus: hfsStatus,
                    blessedFolderID: blessedID,
                    bootFinding: bootFinding,
                    startup68K: startup68K
                ))
            }
        }

        if standaloneHFS {
            let volume = inspectHFSPartition(handle: handle, partitionOffset: 0, partitionSize: fileSize, fileSize: fileSize)
            partitions.append(PartitionRecord(
                id: 0, name: "Standalone Mac volume", type: "Apple_HFS", startBlock: 0,
                blockCount: UInt32(clamping: fileSize / 512), byteOffset: 0, byteSize: fileSize,
                hfsStatus: volume.summary, blessedFolderID: volume.blessedDirID, bootFinding: volume.finding,
                startup68K: volume.startup68K
            ))
        }

        // 4. Generate Bootability Verdict
        let verifiedPartition = partitions.first(where: \.hasVerifiedBootFiles)
        let startup68K = partitions.compactMap(\.startup68K).first
        let hfsPartitions = partitions.filter { $0.type == "Apple_HFS" || $0.type == "Apple_HFSX" }

        let verdictTitle: String
        let verdictDetail: String
        let isBootablePPC: Bool
        var suggestedCmd: String? = nil

        if let partition = verifiedPartition {
            isBootablePPC = true
            verdictTitle = "CLASSIC MAC PPC BOOT FILES VERIFIED"
            verdictDetail = [partition.bootFinding?.detail, "Cold-boot the image in a compatible Mac or UTM profile to verify startup."]
                .compactMap { $0 }.joined(separator: " ")
            if !standaloneHFS { suggestedCmd = "boot cd:\(partition.id),\\:tbxi" }
        } else if let startup68K {
            isBootablePPC = false
            verdictTitle = "CLASSIC MAC 68K BOOT FILES VERIFIED"
            verdictDetail = "Classic boot blocks point to System and Finder in the blessed “\(startup68K.name)” folder. Use a compatible 68k Mac profile such as Quadra in UTM."
        } else if !hfsPartitions.isEmpty {
            isBootablePPC = false
            let finding = hfsPartitions.compactMap(\.bootFinding).first { finding in
                switch finding {
                case .missingBlessing, .staleBlessing: true
                default: false
                }
            }
            verdictTitle = finding == nil ? "MAC FILESYSTEM DETECTED · PPC BOOT UNVERIFIED" : "SYSTEM FOLDER BLESSING NEEDS ATTENTION"
            verdictDetail = (finding ?? hfsPartitions.first?.bootFinding)?.detail ??
                hfsPartitions.first?.hfsStatus ?? "The Mac boot metadata could not be verified."
        } else if hasAPM {
            isBootablePPC = false
            verdictTitle = "APPLE PARTITION MAP DETECTED"
            verdictDetail = "The map has no readable HFS or HFSX entry with verified PowerPC boot files."
        } else if hasISO && hasUDF {
            isBootablePPC = false
            verdictTitle = "ISO 9660 / UDF DATA DISC"
            verdictDetail = "The disc has no recognized Mac startup volume. A supported bridge disc can be rebuilt with a boot-tested classic Mac optical donor."
        } else if hasISO {
            isBootablePPC = false
            verdictTitle = "PC / ISO-9660 ONLY — NOT BOOTABLE ON PPC"
            verdictDetail = "This image contains an ISO-9660 header (\(isoVolID)) with no Apple Partition Map. It was likely dumped on Windows or Linux and stripped of Mac boot metadata."
        } else {
            isBootablePPC = false
            verdictTitle = "UNRECOGNIZED OR RAW UNFORMATTED IMAGE"
            verdictDetail = "No Apple Partition Map (PM) or ISO-9660 volume descriptor was detected. This may be an empty disk container or an unsupported format (e.g., compressed DMG or NDIF)."
        }

        return ImageReport(
            fileName: url.lastPathComponent,
            fileSize: fileSize,
            hasDriverDescriptorMap: hasDDM,
            blockSize: ddmBlockSize,
            hasApplePartitionMap: hasAPM,
            apmBlockStride: apmStride,
            hasISO9660: hasISO,
            hasUDF: hasUDF,
            isoVolumeID: isoVolID,
            partitions: partitions,
            verdictTitle: verdictTitle,
            verdictDetail: verdictDetail,
            isBootablePPC: isBootablePPC,
            has68KBootFiles: startup68K != nil,
            suggestedOpenBIOSCommand: suggestedCmd
        )
    }

    static func hfsWrapperExtent(_ header: Data, partitionSize: UInt64) -> (start: UInt64, length: UInt64)? {
        let allocationSize = UInt64(header.readUInt32BE(at: 20) ?? 0)
        let allocationStart = UInt64(header.readUInt16BE(at: 28) ?? 0) * 512
        let start = allocationStart + UInt64(header.readUInt16BE(at: 126) ?? 0) * allocationSize
        let length = UInt64(header.readUInt16BE(at: 128) ?? 0) * allocationSize
        guard allocationSize > 0, allocationSize.isMultiple(of: 512),
              start <= partitionSize, length >= 1536, length <= partitionSize - start else { return nil }
        return (start, length)
    }

    private static func inspectHFSPartition(handle: FileHandle, partitionOffset: UInt64, partitionSize: UInt64, fileSize: UInt64)
        -> (summary: String, blessedDirID: UInt32?, finding: MacBootCatalog.Finding?, startup68K: MacBootCatalog.Folder?) {
        // Volume Header / Master Directory Block sits 1024 bytes into the partition
        let mdbOffset = partitionOffset + 1024
        guard partitionOffset <= fileSize, partitionSize <= fileSize - partitionOffset,
              partitionSize >= 1536 else {
            return ("Partition truncated past EOF", nil, nil, nil)
        }

        do {
            try handle.seek(toOffset: mdbOffset)
            guard var block = try handle.read(upToCount: 512), block.count == 512 else {
                return ("Unable to read Volume Header", nil, nil, nil)
            }

            var volumeOffset = partitionOffset
            var volumeSize = partitionSize
            var signature = block.readUInt16BE(at: 0) ?? 0
            var wrapped = false
            if signature == 0x4244, let embedded = block.readUInt16BE(at: 124), [0x482B, 0x4858].contains(embedded) {
                guard let extent = hfsWrapperExtent(block, partitionSize: partitionSize) else {
                    return ("Invalid HFS wrapper extent", nil, nil, nil)
                }
                volumeOffset += extent.start
                volumeSize = extent.length
                try handle.seek(toOffset: volumeOffset + 1024)
                guard let embeddedHeader = try handle.read(upToCount: 512), embeddedHeader.count == 512,
                      embeddedHeader.readUInt16BE(at: 0) == embedded else {
                    return ("Missing embedded HFS Plus header", nil, nil, nil)
                }
                block = embeddedHeader
                signature = embedded
                wrapped = true
            }
            let isClassic = signature == 0x4244
            guard isClassic || signature == 0x482B || signature == 0x4858 else {
                return (String(format: "Unknown HFS signature (0x%04X)", signature), nil, nil, nil)
            }
            let format = isClassic ? "HFS Standard" : signature == 0x4858 ? "HFSX" : "HFS+"
            let label = wrapped ? "\(format) in HFS wrapper" : format
            let blessedID = block.readUInt32BE(at: isClassic ? 92 : 80) ?? 0
            let finding = MacBootCatalog.inspect(handle: handle, header: block, offset: volumeOffset,
                                                 length: volumeSize, blessedID: blessedID)
            let startup68K = isClassic ? MacBootCatalog.inspect68K(handle: handle, header: block, offset: volumeOffset,
                                                                  length: volumeSize, blessedID: blessedID) : nil
            return ("\(label) · recorded folder ID \(blessedID)", blessedID, finding, startup68K)
        } catch {
            return ("I/O error reading partition header", nil, nil, nil)
        }
    }
}

// MARK: - SwiftUI Interface

struct ContentView: View {
    @State private var report: ImageReport?
    @State private var errorMessage: String?
    private enum DiscMode: String, CaseIterable, Identifiable {
        case macOS = "Mac OS"
        case playStation = "PlayStation"
        case saturn = "Sega Saturn"

        var id: Self { self }
    }

    @State private var mode = DiscMode.macOS
    private var consoleMode: Bool { mode != .macOS }
    @State private var psReport: PlayStationReport?
    @State private var currentURL: URL?
    @State private var detectedFormat: String?
    @State private var trackFolder: URL?
    @State private var inspection: Task<Void, Never>?
    @State private var hashes: [Int: String] = [:]
    @State private var verifying = false
    @State private var inspecting = false
    @State private var biosMatches: [PlayStationTools.BIOS]?
    @State private var firmwareProfile: PlayStationTools.FirmwareProfile = .regional
    @State private var cueRepair: PlayStationTools.CueRepair?
    @State private var macRepair: MacBlessingRepair.Plan?
    @State private var batch: [PlayStationTools.ScanEntry]?
    @State private var selectedDisc: URL?
    @State private var scanTask: Task<Void, Never>?
    @State private var gameDB: PlayStationCatalog?
    @State private var discDAT: PlayStationCatalog?
    @State private var sectorSummary: CDSectorIntegrity.Summary?
    @State private var toolBusy = false
    @State private var toolError: String?
    @State private var hybridOutput: URL?
    @State private var installerCatalog: MacInstallerCatalog?
    @State private var anthologyNeedsFolderAccess = false
    @State private var convertedFolder: URL?
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 16) {
            // Header & File Picker Bar
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(consoleMode ? "\(mode.rawValue) Disc Inspector" : "HFS / ISO Partition & Blessing Inspector")
                        .font(.headline)
                    Text(consoleMode ? "Inspect boot identity and CD tracks" : "Inspect raw .iso, .toast, .img, or .cdr files for QEMU / UTM PowerPC bootability")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Menu("Catalogs") {
                    Button("Load DuckStation GameDB…") { loadCatalog(gameDB: true) }
                    Button("Load Redump DAT…") { loadCatalog(gameDB: false) }
                }
                .disabled(toolBusy)
                Button(toolBusy ? "Working…" : "Scan Library…") { scanLibrary() }
                    .disabled(toolBusy)
                Button("Open Image...") {
                    pickFile()
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            Picker("Disc type", selection: Binding(get: { mode }, set: { selection in
                guard selection != mode else { return }
                mode = selection
                if let currentURL { analyze(url: currentURL, detectConsole: false) }
            })) {
                ForEach(DiscMode.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)

            if let batch, !batch.isEmpty {
                discSelection(batch)
            }

            if scanTask != nil {
                ProgressView("Scanning disc images…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if inspecting {
                ProgressView("Reading disc image…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if consoleMode, let psReport {
                playStationReportView(psReport)
            } else if !consoleMode, let report {
                reportView(report)
            } else {
                dropZoneView
            }

            if let convertedFolder {
                Button("Show Converted Disc in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([convertedFolder])
                }
            }
            if let toolError {
                Text(toolError).font(.caption).foregroundStyle(.red)
            }
            if let errorMessage = errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
        .padding(20)
        .frame(minWidth: 680, minHeight: 500)
        .sheet(item: $installerCatalog) { MacInstallerCatalogView(catalog: $0) }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    var dropZoneView: some View {
        VStack(spacing: 12) {
            Image(systemName: "opticaldisc")
                .font(.system(size: 44))
                .foregroundColor(isTargeted ? .accentColor : .secondary)
            Text("Drop disc images or a folder here")
                .font(.title3)
                .fontWeight(.medium)
            Text("BootInspector detects Mac OS, ISO 9660, PlayStation, and Sega Saturn images.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8]))
                .foregroundColor(isTargeted ? .accentColor : .gray.opacity(0.4))
        )
    }

    func reportView(_ r: ImageReport) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Verdict Banner
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: r.hasRecognizedMacStartup ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 28))
                        .foregroundColor(r.hasRecognizedMacStartup ? .green : .orange)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(r.verdictTitle)
                            .font(.headline)
                            .foregroundColor(r.hasRecognizedMacStartup ? .green : .orange)
                        Text(r.verdictDetail)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)

                        if let cmd = r.suggestedOpenBIOSCommand {
                            HStack {
                                Text("OpenBIOS Manual Boot:")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Text(cmd)
                                    .font(.system(.caption, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.black.opacity(0.15))
                                    .cornerRadius(4)
                            }
                            .padding(.top, 4)
                        }
                    }
                    Spacer()
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill((r.hasRecognizedMacStartup ? Color.green : Color.orange).opacity(0.12))
                )

                // Low-Level Header Summary Grid
                GroupBox("Image Structure & Volume Descriptors") {
                    VStack(spacing: 8) {
                        infoRow("File Name", r.fileName)
                        infoRow("Total Size", ByteCountFormatter.string(fromByteCount: Int64(r.fileSize), countStyle: .file))
                        infoRow("Block 0 Driver Map (ER)", r.hasDriverDescriptorMap ? "Present (\(r.blockSize)-byte logical blocks)" : "Missing")
                        infoRow("Apple Partition Map (PM)", r.hasApplePartitionMap ? "Present (\(r.apmBlockStride)-byte sector stride, \(r.partitions.count) entries)" : "Not Found")
                        infoRow("ISO-9660 Descriptor (CD001)", r.hasISO9660 ? "Present (Volume ID: \"\(r.isoVolumeID)\")" : "Not Found")
                    }
                    .padding(6)
                }

                if r.hasISO9660 && r.hasUDF && !r.hasApplePartitionMap && r.partitions.isEmpty {
                    HStack {
                        Button("Build Bootable Hybrid Copy…") { buildHybridCopy() }
                            .disabled(toolBusy)
                        if anthologyDisc != nil {
                            Button("Browse Anthology Installers…") { browseAnthologyInstallers() }
                                .disabled(toolBusy)
                            Button("Mount Disc Image") { mountAnthologyImage() }
                                .disabled(toolBusy)
                            if anthologyNeedsFolderAccess {
                                Button("Grant Installer Folder Access…") { browseAnthologyInstallers(grantAccess: true) }
                                    .disabled(toolBusy)
                            }
                        }
                        if let hybridOutput {
                            Button("Show Hybrid Copy in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([hybridOutput])
                            }
                        }
                    }
                }

                // Partition Map Table
                GroupBox(r.hasApplePartitionMap ? "Apple Partition Map Entries" : "Mac Volumes") {
                    if r.partitions.isEmpty {
                        Text("No Apple Partition Map entries exist in this image.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(r.partitions) { part in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(r.hasApplePartitionMap ? "Partition #\(part.id): \(part.name)" : part.name)
                                            .font(.system(.subheadline, design: .monospaced))
                                            .fontWeight(.bold)
                                        Spacer()
                                        Text(part.type)
                                            .font(.system(.caption, design: .monospaced))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background((part.hasVerifiedBootFiles || part.startup68K != nil) ? Color.green.opacity(0.2) : Color.secondary.opacity(0.15))
                                            .cornerRadius(4)
                                    }

                                    Text("Start Block: \(part.startBlock)  |  Blocks: \(part.blockCount)  |  Size: \(ByteCountFormatter.string(fromByteCount: Int64(part.byteSize), countStyle: .file))")
                                        .font(.caption)
                                        .foregroundColor(.secondary)

                                    if let hfs = part.hfsStatus {
                                        HStack(spacing: 6) {
                                            Image(systemName: (part.hasVerifiedBootFiles || part.startup68K != nil) ? "checkmark.circle.fill" : "questionmark.circle")
                                                .foregroundColor((part.hasVerifiedBootFiles || part.startup68K != nil) ? .green : .secondary)
                                            Text(hfs)
                                                .font(.caption)
                                                .fontWeight(.medium)
                                        }
                                        .padding(.top, 2)
                                    }
                                    if let startup = part.startup68K {
                                        Text("68k startup folder: \(startup.name)").font(.caption).foregroundStyle(.secondary)
                                    }
                                    if let finding = part.bootFinding, part.startup68K == nil || part.hasVerifiedBootFiles {
                                        Text(finding.detail).font(.caption).foregroundStyle(.secondary)
                                        if r.hasApplePartitionMap {
                                            macRepairControls(for: part.id, finding: finding)
                                            if let startup = MacOpticalRecovery.startupFolder(in: part) {
                                                Button("Recover as HFS Standard CD…") {
                                                    recoverOpticalStartup(partitionID: part.id, folder: startup)
                                                }
                                                .disabled(toolBusy)
                                            }
                                        }
                                    }
                                }
                                .padding(8)
                                .background(Color.primary.opacity(0.04))
                                .cornerRadius(6)
                            }
                        }
                        .padding(4)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func macRepairControls(for partitionID: Int, finding: MacBootCatalog.Finding) -> some View {
        if let plan = macRepair, plan.partitionID == partitionID {
            VStack(alignment: .leading, spacing: 6) {
                Text("Repair preview").font(.subheadline.bold())
                Text("Set the startup folder to \(plan.folder.name) (CNID \(plan.folder.id)).")
                Text("Current startup ID \(plan.currentID) · Classic Mac OS ID \(plan.classicID)")
                Text("Both HFS+ volume headers will be updated in the new image. Verify startup by cold-booting the copy.")
                if !plan.hasClassicBootBlockSignature {
                    Text("The volume lacks the classic boot block signature. This repair only restores the startup folder IDs.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Cancel") { macRepair = nil }.disabled(toolBusy)
                    Button("Save Repaired Image…") { saveMacRepair(plan) }.disabled(toolBusy)
                }
            }
            .padding(.vertical, 6)
        } else {
            switch finding {
            case .missingBlessing(let folders), .staleBlessing(let folders):
                Menu("Preview Blessing Repair") {
                    ForEach(folders, id: \.id) { folder in
                        Button("\(folder.name) (CNID \(folder.id))") { previewMacRepair(partitionID, folderID: folder.id) }
                    }
                }
                .disabled(toolBusy)
            default:
                EmptyView()
            }
        }
    }

    private func previewMacRepair(_ partitionID: Int, folderID: UInt32) {
        guard let source = currentURL else { return }
        let folder = trackFolder
        toolBusy = true
        toolError = nil
        macRepair = nil
        Task {
            defer { toolBusy = false }
            let outcome = await Task.detached(priority: .utility) {
                let scope = folder?.startAccessingSecurityScopedResource() ?? false
                defer { if scope { folder?.stopAccessingSecurityScopedResource() } }
                return try MacBlessingRepair.preview(source, partitionID: partitionID, folderID: folderID)
            }.result
            guard currentURL == source, !consoleMode else { return }
            switch outcome {
            case .success(let plan): macRepair = plan
            case .failure(let error): toolError = error.localizedDescription
            }
        }
    }

    private var anthologyDisc: AnthologyDisc? {
        guard let report, report.hasISO9660, report.hasUDF,
              !report.hasApplePartitionMap, report.partitions.isEmpty else { return nil }
        return AnthologyDisc(volumeID: report.isoVolumeID)
    }

    private func mountAnthologyImage() {
        guard let source = currentURL, let disc = anthologyDisc else { return }
        toolError = nil
        AnthologyMounts.shared.mount(source, disc: disc) { error in
            guard currentURL == source else { return }
            toolError = error
        }
    }

    private func browseAnthologyInstallers(grantAccess: Bool = false) {
        guard let source = currentURL, let disc = anthologyDisc else { return }
        toolBusy = true
        toolError = nil
        Task {
            defer { toolBusy = false }
            let mounts = AnthologyMounts.shared
            if mounts.volume(for: source, disc: disc) == nil, !mounts.isMounting {
                mountAnthologyImage()
            }
            await mounts.finishPendingMount()
            guard currentURL == source, !consoleMode else { return }
            guard let mounted = mounts.volume(for: source, disc: disc) else {
                if toolError == nil { toolError = "The anthology volume is unavailable. Use Mount Disc Image to retry." }
                return
            }
            let releases = mounted.appendingPathComponent("Releases", isDirectory: true)
            let bookmarkKey = "anthology-releases-bookmark:" + source.standardizedFileURL.path
            let folder: URL
            if grantAccess {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.directoryURL = mounted
                panel.prompt = "Grant Access"
                panel.message = "Select the Releases folder on the mounted anthology disc."
                guard panel.runModal() == .OK, let selection = panel.url else { return }
                guard selection.path == releases.path else {
                    toolError = "Select the Releases folder on this anthology volume."
                    return
                }
                folder = selection
            } else if let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) {
                var stale = false
                let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                        relativeTo: nil, bookmarkDataIsStale: &stale)
                if let resolved, resolved.path == releases.path {
                    folder = resolved
                } else {
                    folder = releases
                }
            } else {
                folder = releases
            }
            let result = await scanAnthology(folder)
            guard currentURL == source, !consoleMode else { return }
            switch result {
            case .success(let catalog):
                if grantAccess {
                    let scope = folder.startAccessingSecurityScopedResource()
                    defer { if scope { folder.stopAccessingSecurityScopedResource() } }
                    if let bookmark = try? folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                               includingResourceValuesForKeys: nil, relativeTo: nil) {
                        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
                    }
                }
                anthologyNeedsFolderAccess = false
                installerCatalog = catalog
            case .failure(let error):
                anthologyNeedsFolderAccess = !grantAccess
                toolError = error.localizedDescription
            }
        }
    }

    private func scanAnthology(_ folder: URL) async -> Result<MacInstallerCatalog, any Error> {
        await Task.detached(priority: .utility) {
            try MacInstallerCatalog.scan(folder)
        }.result
    }

    private func buildHybridCopy() {
        guard let source = currentURL else { return }
        let donorPicker = NSOpenPanel()
        donorPicker.prompt = "Choose Donor"
        donorPicker.message = "Choose a classic HFS optical image that already boots on the target Mac."
        donorPicker.allowedContentTypes = [.item]
        guard donorPicker.runModal() == .OK, let donor = donorPicker.url,
              let directory = selectFolder("Choose Hybrid Output Folder") else { return }
        let filename = source.deletingPathExtension().lastPathComponent + " (bootable hybrid).iso"
        let output = directory.appendingPathComponent(filename)
        let folder = trackFolder
        hybridOutput = nil
        toolBusy = true
        toolError = nil
        Task {
            defer { toolBusy = false }
            let result = await Task.detached(priority: .utility) {
                let scoped = folder?.startAccessingSecurityScopedResource() ?? false
                defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
                try MacHybridImage.build(source: source, donor: donor, destination: output, outputFolder: directory)
            }.result
            guard currentURL == source, !consoleMode else { return }
            switch result {
            case .success: hybridOutput = output
            case .failure(let error): toolError = error.localizedDescription
            }
        }
    }

    private func recoverOpticalStartup(partitionID: Int, folder: MacBootCatalog.Folder) {
        guard let source = currentURL else { return }
        let donorPanel = NSOpenPanel()
        donorPanel.title = "Choose Bootable HFS Standard Donor"
        donorPanel.prompt = "Use Donor Image"
        donorPanel.message = "Choose an optical image that already boots the same Mac OS release on the target Mac. The recovered copy will replace the donor’s System Folder."
        donorPanel.allowedContentTypes = [.item]
        guard donorPanel.runModal() == .OK, let donor = donorPanel.url else { return }
        let filename = source.deletingPathExtension().lastPathComponent + " (HFS Standard recovery).iso"
        guard let destination = exportDestination(filename, directory: source.deletingLastPathComponent()) else { return }

        toolBusy = true
        toolError = nil
        let sourceDirectory = trackFolder
        let session = MacInstallerExportSession.shared
        session.task = Task {
            let work = FileManager.default.temporaryDirectory
                .appendingPathComponent("BootInspector-installer-\(UUID().uuidString)", isDirectory: true)
            var mount: MacInstallerMount?
            var grant: URL?
            defer {
                grant?.stopAccessingSecurityScopedResource()
                do {
                    try mount?.eject()
                    if FileManager.default.fileExists(atPath: work.path) {
                        try FileManager.default.removeItem(at: work)
                    }
                } catch {
                    let message = "Couldn’t clean up the temporary startup volume. Eject it in Finder if it is still mounted."
                    toolError = toolError.map { "\($0) \(message)" } ?? message
                }
                toolBusy = false
                session.task = nil
            }
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
                let image = work.appendingPathComponent("startup.img")
                let extraction = Task.detached(priority: .utility) {
                    let scope = sourceDirectory?.startAccessingSecurityScopedResource() == true
                    defer { if scope { sourceDirectory?.stopAccessingSecurityScopedResource() } }
                    try MacOpticalRecovery.prepareSource(source, partitionID: partitionID, folder: folder, to: image)
                }
                try await withTaskCancellationHandler { try await extraction.value } onCancel: { extraction.cancel() }
                let temporaryMount = try await MacInstallerMount.open(image, expectedName: nil)
                mount = temporaryMount
                temporaryMount.remember(scratch: work)
                try Task.checkCancellation()

                var startup = temporaryMount.volume.appendingPathComponent(folder.name, isDirectory: true)
                do {
                    _ = try FileManager.default.contentsOfDirectory(atPath: startup.path)
                } catch {
                    let picker = NSOpenPanel()
                    picker.canChooseFiles = false
                    picker.canChooseDirectories = true
                    picker.directoryURL = startup
                    picker.title = "Allow Access to the System Folder"
                    picker.prompt = "Allow and Continue"
                    picker.message = "Select the System Folder on the temporary read-only volume, or select the volume itself."
                    guard let selection = await session.choose(picker) else { return }
                    guard let selectedFolder = temporaryMount.installerFolder(granted: selection, exporting: startup) else {
                        throw MacHybridImage.Failure("Choose the System Folder on the temporary volume opened by BootInspector.")
                    }
                    if selection.startAccessingSecurityScopedResource() { grant = selection }
                    startup = selectedFolder
                }
                let resolvedStartup = startup
                let worker = Task.detached(priority: .utility) {
                    try MacOpticalRecovery.build(donor: donor, mountedSystem: resolvedStartup,
                                                 destination: destination, in: work)
                }
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                if currentURL == source, !consoleMode { open(url: destination) }
            } catch is CancellationError {
                return
            } catch {
                toolError = error.localizedDescription
            }
        }
    }

    private func saveMacRepair(_ plan: MacBlessingRepair.Plan) {
        guard let source = currentURL else { return }
        let name = source.deletingPathExtension().lastPathComponent + " (repaired)"
        let filename = source.pathExtension.isEmpty ? name : name + "." + source.pathExtension
        guard let target = exportDestination(filename, directory: source.deletingLastPathComponent()) else { return }
        let folder = trackFolder
        toolBusy = true
        toolError = nil
        Task {
            defer { toolBusy = false }
            let outcome = await Task.detached(priority: .utility) {
                let scope = folder?.startAccessingSecurityScopedResource() ?? false
                defer { if scope { folder?.stopAccessingSecurityScopedResource() } }
                try MacBlessingRepair.saveCopy(of: source, to: target, plan: plan)
            }.result
            guard currentURL == source, !consoleMode else { return }
            switch outcome {
            case .success: open(url: target)
            case .failure(let error): toolError = error.localizedDescription
            }
        }
    }

    func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .fontWeight(.medium)
        }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.item]
        guard panel.runModal() == .OK else { return }
        if panel.urls.count == 1, let url = panel.url { open(url: url) }
        else if !panel.urls.isEmpty { scanSelection(panel.urls) }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !files.isEmpty else { return false }
        let pending = DispatchGroup()
        var urls: [Int: URL] = [:]
        for (index, provider) in files.enumerated() {
            pending.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async {
                    if let url, url.isFileURL { urls[index] = url }
                    pending.leave()
                }
            }
        }
        pending.notify(queue: .main) {
            let selection = urls.keys.sorted().compactMap { urls[$0] }
            if selection.count == 1, let file = selection.first { open(url: file) }
            else if !selection.isEmpty { scanSelection(selection) }
            else { toolError = "The dropped files could not be opened." }
        }
        return true
    }

    private func open(url: URL, from entry: PlayStationTools.ScanEntry? = nil) {
        AnthologyMounts.shared.select(url)
        anthologyNeedsFolderAccess = false
        inspection?.cancel()
        if entry == nil {
            scanTask?.cancel()
            if scanTask != nil { toolBusy = false }
            scanTask = nil
            batch = nil
        }
        selectedDisc = entry?.id
        currentURL = nil
        psReport = nil
        report = nil
        cueRepair = nil
        macRepair = nil
        hybridOutput = nil
        inspecting = true
        errorMessage = nil
        toolError = nil
        let folder = entry?.accessFolder
        trackFolder = folder
        inspection = Task {
            do {
                let (image, type) = try await Task.detached(priority: .userInitiated) {
                    let scoped = folder?.startAccessingSecurityScopedResource() ?? false
                    let fileScoped = url.startAccessingSecurityScopedResource()
                    defer {
                        if scoped { folder?.stopAccessingSecurityScopedResource() }
                        if fileScoped { url.stopAccessingSecurityScopedResource() }
                    }
                    let image = entry == nil ? PlayStationInspector.preferredCue(for: url) ?? url : url
                    return (image, try DiscImageType.detect(image))
                }.value
                guard !Task.isCancelled else { return }
                if type == .folder {
                    inspecting = false
                    scanSelection([url])
                    return
                }
                currentURL = image
                detectedFormat = nil
                let usePlayStation: Bool
                switch type {
                case .playStation(let format):
                    detectedFormat = format
                    usePlayStation = true
                case .mac, .iso9660: usePlayStation = false
                case .unknown: usePlayStation = consoleMode
                case .folder: return
                }
                if !usePlayStation { mode = .macOS }
                else if mode == .macOS { mode = .playStation }
                analyze(url: image)
            } catch {
                guard !Task.isCancelled else { return }
                inspecting = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func analyze(url: URL, detectConsole: Bool = true) {
        AnthologyMounts.shared.select(url)
        anthologyNeedsFolderAccess = false
        inspection?.cancel()
        errorMessage = nil
        toolError = nil
        convertedFolder = nil
        if firmwareProfile == .alundra { firmwareProfile = .regional }
        macRepair = nil
        psReport = nil
        report = nil
        hashes = [:]
        sectorSummary = nil
        verifying = false
        if consoleMode {
            inspecting = true
            let folder = trackFolder
            let format = detectedFormat
            inspection = Task {
                do {
                    let result = try await Task.detached(priority: .userInitiated) {
                        let scoped = folder?.startAccessingSecurityScopedResource() ?? false
                        defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
                        return try PlayStationInspector.inspect(url, detectedFormat: format)
                    }.value
                    guard !Task.isCancelled else { return }
                    presentConsole(result, detectConsole: detectConsole)
                } catch {
                    guard !Task.isCancelled else { return }
                    errorMessage = error.localizedDescription
                }
                inspecting = false
            }
        } else {
            inspecting = true
            let folder = trackFolder
            inspection = Task {
                let worker = Task.detached(priority: .userInitiated) {
                    let scoped = folder?.startAccessingSecurityScopedResource() ?? false
                    defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
                    return try DiskImageInspector.inspect(url: url)
                }
                let result = await withTaskCancellationHandler {
                    await worker.result
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                inspecting = false
                switch result {
                case .success(let image):
                    report = image
                    if anthologyDisc != nil { mountAnthologyImage() }
                case .failure(let error): errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func presentConsole(_ input: PlayStationReport, detectConsole: Bool) {
        var result = input
        let detected: DiscMode? = if result.saturn != nil {
            .saturn
        } else if result.bootPath != nil || result.config != nil {
            .playStation
        } else {
            nil
        }
        if let detected, detected != mode {
            if detectConsole {
                mode = detected
            } else {
                errorMessage = "This image contains a \(detected.rawValue) disc. Select that inspection mode to view it."
                return
            }
        }
        if mode == .saturn && result.saturn == nil {
            result.warnings.removeAll { $0.hasPrefix("No PlayStation boot entry") }
            if result.members.isEmpty && !result.canUseCHDTool {
                result.warnings.append("No Sega Saturn boot header was found.")
            }
        }
        psReport = result
    }

    private func grantTrackFolder(for url: URL) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = url.deletingLastPathComponent()
        panel.prompt = "Grant Access"
        if panel.runModal() == .OK {
            trackFolder = panel.url
            analyze(url: url)
        }
    }

    private func verifyTracks(_ report: PlayStationReport) {
        let folder = trackFolder
        verifying = true
        errorMessage = nil
        inspection = Task {
            let worker = Task.detached(priority: .utility) {
                let scoped = folder?.startAccessingSecurityScopedResource() ?? false
                let imageScope = report.file.startAccessingSecurityScopedResource()
                defer {
                    if scoped { folder?.stopAccessingSecurityScopedResource() }
                    if imageScope { report.file.stopAccessingSecurityScopedResource() }
                }
                return try PlayStationInspector.trackHashes(report)
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                hashes = result
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "Could not hash tracks: \(error.localizedDescription)"
            }
            verifying = false
        }
    }

    private func inspectUsingCHDTool(_ report: PlayStationReport) {
        let panel = NSOpenPanel()
        panel.prompt = "Use chdman"
        panel.message = "Choose the chdman executable from your MAME tools installation."
        guard panel.runModal() == .OK, let tool = panel.url else { return }
        let folder = trackFolder
        inspecting = true
        errorMessage = nil
        inspection = Task {
            do {
                let result = try await Task.detached(priority: .utility) {
                    let scoped = folder?.startAccessingSecurityScopedResource() ?? false
                    defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
                    return try PlayStationInspector.inspectUsingCHDTool(report.file, tool: tool)
                }.value
                guard !Task.isCancelled else { return }
                presentConsole(result, detectConsole: true)
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "Could not inspect the CHD boot data: \(error.localizedDescription)"
            }
            inspecting = false
        }
    }

    private func convertCue(_ report: PlayStationReport, makeCHD: Bool) {
        func choose(_ message: String, directory: Bool = false) -> URL? {
            let panel = NSOpenPanel()
            panel.message = message
            panel.canChooseDirectories = directory
            panel.canChooseFiles = !directory
            return panel.runModal() == .OK ? panel.url : nil
        }
        var ffmpeg: URL?
        if report.tracks.contains(where: { $0.cueFileType == "MP3" }) {
            guard let tool = Bundle.main.url(forAuxiliaryExecutable: "ffmpeg") ??
                choose("Choose the FFmpeg executable to decode the MP3 audio tracks.") else { return }
            ffmpeg = tool
        }
        var chdman: URL?
        if makeCHD {
            guard let tool = Bundle.main.url(forAuxiliaryExecutable: "chdman") ??
                choose("Choose the chdman executable from your MAME tools installation.") else { return }
            chdman = tool
        }
        guard let parent = choose("Choose a destination folder for the converted disc.", directory: true) else { return }
        let sourceFolder = trackFolder
        let tools = (ffmpeg, chdman)
        toolBusy = true
        toolError = nil
        convertedFolder = nil
        Task {
            defer { toolBusy = false }
            do {
                convertedFolder = try await Task.detached(priority: .utility) {
                    let scoped = sourceFolder?.startAccessingSecurityScopedResource() ?? false
                    defer { if scoped { sourceFolder?.stopAccessingSecurityScopedResource() } }
                    return try CueConversion.export(cue: report.file, to: parent, ffmpeg: tools.0, chdman: tools.1)
                }.value
            } catch {
                toolError = error.localizedDescription
            }
        }
    }

    private func verifySectors(_ report: PlayStationReport) {
        let folder = trackFolder
        toolBusy = true
        toolError = nil
        sectorSummary = nil
        Task {
            defer { toolBusy = false }
            do {
                let summary = try await Task.detached(priority: .utility) {
                    let folderScope = folder?.startAccessingSecurityScopedResource() ?? false
                    let imageScope = report.file.startAccessingSecurityScopedResource()
                    defer {
                        if folderScope { folder?.stopAccessingSecurityScopedResource() }
                        if imageScope { report.file.stopAccessingSecurityScopedResource() }
                    }
                    return try CDSectorIntegrity.scan(report.tracks)
                }.value
                if psReport?.file == report.file { sectorSummary = summary }
            } catch { toolError = error.localizedDescription }
        }
    }

    private func selectFolder(_ prompt: String, at directory: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = directory
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func scanBIOS() {
        guard let folder = selectFolder("Scan BIOS Folder") else { return }
        toolBusy = true
        toolError = nil
        Task {
            defer { toolBusy = false }
            do {
                biosMatches = try await Task.detached(priority: .utility) {
                    try PlayStationTools.scanBIOS(in: folder)
                }.value
            } catch { toolError = error.localizedDescription }
        }
    }

    private func loadCatalog(gameDB isGameDB: Bool) {
        let panel = NSOpenPanel()
        panel.prompt = "Load Catalog"
        panel.allowedContentTypes = (isGameDB ? ["yaml", "yml"] : ["xml", "dat"])
            .compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        toolBusy = true
        toolError = nil
        Task {
            defer { toolBusy = false }
            do {
                let catalog = try await Task.detached(priority: .utility) { try PlayStationCatalog(url: url) }.value
                guard isGameDB == !catalog.discs.isEmpty else {
                    throw PlayStationInspector.InspectionError("Choose the load command that matches this catalog format.")
                }
                if isGameDB { gameDB = catalog } else { discDAT = catalog }
            } catch { toolError = error.localizedDescription }
        }
    }

    private func scanLibrary() {
        guard let folder = selectFolder("Scan Disc Library") else { return }
        scanSelection([folder])
    }

    private func scanSelection(_ urls: [URL]) {
        guard !toolBusy || scanTask != nil else {
            toolError = "Wait for the current library tool to finish."
            return
        }
        scanTask?.cancel()
        inspection?.cancel()
        inspecting = false
        errorMessage = nil
        toolError = nil
        let gameDB = gameDB
        let dat = discDAT
        toolBusy = true
        scanTask = Task {
            let worker = Task.detached(priority: .utility) {
                try PlayStationTools.scanEntries(urls, gameDB: gameDB, dat: dat)
            }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            scanTask = nil
            toolBusy = false
            switch result {
            case .success(let entries):
                batch = entries
                if let entry = PlayStationTools.initialScanEntry(entries) {
                    open(url: entry.file, from: entry)
                } else {
                    selectedDisc = nil
                    AnthologyMounts.shared.release()
                    currentURL = nil
                    report = nil
                    psReport = nil
                    toolError = "No disc images were found."
                }
            case .failure(let error):
                toolError = error.localizedDescription
            }
        }
    }

    private func previewRepair(for report: PlayStationReport) {
        let panel = NSOpenPanel()
        panel.directoryURL = report.file.deletingLastPathComponent()
        panel.prompt = "Preview Replacement"
        guard panel.runModal() == .OK, let replacement = panel.url else { return }
        toolBusy = true
        toolError = nil
        let folder = trackFolder
        Task {
            defer { toolBusy = false }
            do {
                cueRepair = try await Task.detached(priority: .userInitiated) {
                    try PlayStationTools.previewCueRepair(report.file, with: replacement, folder: folder)
                }.value
            } catch { toolError = error.localizedDescription }
        }
    }

    private func cueRepairPreview(_ repair: PlayStationTools.CueRepair) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Preview CUE Repair").font(.headline)
            infoRow("Missing file", repair.originalName)
            infoRow("Replacement", repair.replacementName)
            if let serial = repair.serial { infoRow("Replacement serial", serial) }
            Text("Save a repaired copy beside its BIN files. The original CUE stays in place.")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { cueRepair = nil }
                Button("Save Repaired Copy…") {
                    let directory = repair.source.deletingPathExtension().deletingLastPathComponent().standardizedFileURL
                    let defaultName = repair.source.deletingPathExtension().lastPathComponent + " (repaired).cue"
                    if let destination = exportDestination(defaultName, directory: directory) {
                        guard destination.deletingLastPathComponent().standardizedFileURL == directory,
                              destination.pathExtension.lowercased() == "cue",
                              !FileManager.default.fileExists(atPath: destination.path) else {
                            toolError = "Choose a new .cue filename in the original disc folder."
                            cueRepair = nil
                            return
                        }
                        do {
                            try repair.data.write(to: destination, options: .withoutOverwriting)
                            cueRepair = nil
                            open(url: destination)
                        } catch {
                            toolError = error.localizedDescription
                            cueRepair = nil
                        }
                    }
                }
            }
        }
        .padding(6)
        .textSelection(.enabled)
    }

    private func exportDestination(_ filename: String, directory: URL? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        panel.directoryURL = directory
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func discSelection(_ entries: [PlayStationTools.ScanEntry]) -> some View {
        HStack {
            if entries.count > 1 {
                Picker("Disc", selection: Binding(get: { selectedDisc }, set: { id in
                    guard id != selectedDisc, let entry = entries.first(where: { $0.id == id }) else { return }
                    open(url: entry.file, from: entry)
                })) {
                    ForEach(entries) { item in
                        Text(item.record.path).tag(Optional(item.id))
                    }
                }
                .accessibilityIdentifier("disc-selection")
            }
            Spacer()
            Menu("Export Scan") {
                Button("CSV…") { exportScan(entries, asJSON: false) }
                Button("JSON…") { exportScan(entries, asJSON: true) }
            }
            .fixedSize()
        }
    }

    private func exportScan(_ entries: [PlayStationTools.ScanEntry], asJSON: Bool) {
        let records = entries.map(\.record)
        guard let url = exportDestination(asJSON ? "Disc Image Scan.json" : "Disc Image Scan.csv") else { return }
        do {
            if asJSON {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(records).write(to: url, options: .atomic)
            } else {
                try PlayStationTools.batchCSV(records).write(to: url, atomically: true, encoding: .utf8)
            }
        } catch {
            toolError = error.localizedDescription
        }
    }

    private func playStationReportView(_ report: PlayStationReport) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(report.saturn != nil ? "Sega Saturn boot header detected" :
                        (report.bootValid ? "PlayStation boot entry verified" :
                            (report.members.isEmpty ? "Boot entry unverified" : "Disc playlist")),
                      systemImage: report.bootValid || report.saturn != nil ? "checkmark.seal.fill" : "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(report.bootValid || report.saturn != nil ? .green : .orange)
                GroupBox("Disc identity") {
                    VStack(spacing: 7) {
                        infoRow("Image", report.file.lastPathComponent)
                        infoRow("Format", report.format)
                        infoRow("Size", ByteCountFormatter.string(fromByteCount: Int64(report.size), countStyle: .file))
                        if let saturn = report.saturn {
                            infoRow("Console", "Sega Saturn")
                            infoRow("Title", saturn.title)
                            infoRow("Product code", saturn.productCode)
                            infoRow("Version", saturn.version)
                            infoRow("Release date (YYYYMMDD)", saturn.releaseDate)
                            infoRow("Disc", saturn.discNumber)
                            infoRow("Region", report.region)
                        } else if mode == .playStation {
                            infoRow("Serial", report.serial ?? "Unknown")
                            infoRow("Region", report.region)
                            ForEach(report.regions.keys.sorted(), id: \.self) { key in
                                infoRow(key, report.regions[key] ?? "")
                            }
                            infoRow("Region-matched BIOS", report.bios)
                            Picker("Firmware profile", selection: $firmwareProfile) {
                                Text(PlayStationTools.FirmwareProfile.regional.rawValue)
                                    .tag(PlayStationTools.FirmwareProfile.regional)
                                Text(PlayStationTools.FirmwareProfile.beetle.rawValue)
                                    .tag(PlayStationTools.FirmwareProfile.beetle)
                                if report.serial == "SLES-01135" {
                                    Text(PlayStationTools.FirmwareProfile.alundra.rawValue)
                                        .tag(PlayStationTools.FirmwareProfile.alundra)
                                }
                            }
                            if firmwareProfile == .alundra {
                                infoRow("Required firmware", "SCPH-5552 · exact SHA-256 match")
                            }
                            if firmwareProfile == .beetle {
                                infoRow("Firmware", "SCPH-5500 / 5501 / 5502 by region")
                                infoRow("Optional PSP firmware", "PSXONPSP660.bin · enable Override BIOS")
                            }
                            Button("Scan BIOS Folder…") { scanBIOS() }.disabled(toolBusy)
                            if let biosMatches {
                                let matches = biosMatches.filter { firmwareProfile.matches($0, region: report.region) }
                                if matches.isEmpty {
                                    Text("No matching known BIOS in the selected folder.").font(.caption)
                                } else {
                                    ForEach(matches) { match in
                                        infoRow(match.model, match.file.lastPathComponent)
                                    }
                                }
                            }
                            infoRow("ISO 9660 volume", report.volume ?? "Unavailable")
                            infoRow("Boot path", report.bootPath ?? "Unavailable")
                            let assessment = PlayStationTools.assess(report, gameDB: gameDB, dat: discDAT, hashes: hashes)
                            infoRow("SBI companion", assessment.sbi)
                            infoRow("LibCrypt", assessment.libCrypt)
                            if let title = assessment.title { infoRow("Catalog title", title) }
                            if let match = assessment.match { infoRow("Catalog match", match) }
                            if report.hasSUB { infoRow("SUB companion", "Present") }
                            if let details = report.bootDetails { infoRow("PS-X EXE", details) }
                        }
                    }
                    .textSelection(.enabled)
                    .padding(6)
                }
                if let cueRepair, cueRepair.source == report.file {
                    GroupBox { cueRepairPreview(cueRepair) }
                }
                if !report.members.isEmpty {
                    GroupBox("Playlist discs") {
                        VStack(alignment: .leading) {
                            ForEach(Array(report.members.enumerated()), id: \.offset) { member in
                                Button("Disc \(member.offset + 1) · \(member.element.lastPathComponent)") {
                                    currentURL = member.element
                                    detectedFormat = nil
                                    analyze(url: member.element)
                                }
                            }
                            Button("Grant Playlist Folder Access…") { grantTrackFolder(for: report.file) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    }
                }
                if report.members.isEmpty {
                    GroupBox("Tracks") {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(report.tracks) { track in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Track \(track.id) · \(track.type)").font(.headline)
                                    Text(track.file.lastPathComponent)
                                    Text(trackSummary(track))
                                    if let hash = hashes[track.id] { Text("SHA-1 \(hash)").monospaced() }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if report.canUseCHDTool {
                                Button("Inspect With chdman…") { inspectUsingCHDTool(report) }
                            }
                            if report.format == "CUE", report.warnings.contains(where: { $0.hasPrefix("Missing or unreadable track file:") }) {
                                Button("Preview CUE Repair…") { previewRepair(for: report) }.disabled(toolBusy)
                            }
                            if report.format == "CUE" && !report.tracks.isEmpty {
                                if report.tracks.contains(where: { $0.cueFileType == "MP3" }) {
                                    Button("Convert MP3 Tracks to WAV…") { convertCue(report, makeCHD: false) }
                                        .disabled(toolBusy)
                                }
                                Button("Export Verified CHD…") { convertCue(report, makeCHD: true) }
                                    .disabled(toolBusy)
                            }
                            if ["CUE", "CCD", "MDS", "TOC", "GDI"].contains(report.format) {
                                Button("Grant Track Folder Access…") { grantTrackFolder(for: report.file) }
                            }
                            if report.tracks.contains(where: { $0.storedByteCount != nil }) {
                                Button(verifying ? "Hashing…" : "Calculate Track SHA-1") { verifyTracks(report) }
                                    .disabled(verifying)
                            }
                            if report.tracks.contains(where: CDSectorIntegrity.supports) {
                                Button(toolBusy ? "Working…" : "Verify Raw Sector EDC/ECC") { verifySectors(report) }
                                    .disabled(toolBusy)
                            }
                            if let sectorSummary {
                                infoRow("Raw sectors checked", sectorSummary.sectors.formatted())
                                infoRow("EDC mismatches", "\(sectorSummary.edcMismatches) / \(sectorSummary.checkedEDC)")
                                infoRow("ECC mismatches", "\(sectorSummary.eccMismatches) / \(sectorSummary.checkedECC)")
                                infoRow("Malformed headers", sectorSummary.malformedHeaders.formatted())
                                infoRow("Form 2 without EDC", sectorSummary.omittedForm2EDC.formatted())
                                infoRow("Other unchecked sector modes", sectorSummary.uncheckedSectors.formatted())
                                ForEach(sectorSummary.examples, id: \.self) { Text($0) }
                            }
                        }
                        .font(.caption)
                        .textSelection(.enabled)
                        .padding(6)
                    }
                }
                if !report.warnings.isEmpty {
                    GroupBox("Inspection notes") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(report.warnings.enumerated()), id: \.offset) { entry in
                                Text(entry.element).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .font(.caption)
                        .padding(6)
                    }
                }
                if let config = report.config {
                    DisclosureGroup("SYSTEM.CNF") {
                        Text(config).monospaced().textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func trackSummary(_ track: PlayStationTrack) -> String {
        let size = track.sectorBytes.map { "\($0) bytes/sector" } ?? "Sector size unknown"
        let start = track.start.map { "Start \($0)" } ?? "Start unknown"
        let length = track.frames.map { "Length \($0) sectors (\($0 / 75)s)" } ?? "Length unknown"
        return "\(size) · \(start) · \(length) · Pregap \(track.pregap + track.storedPregap) sectors"
    }
}
