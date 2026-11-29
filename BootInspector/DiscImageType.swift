import Foundation

nonisolated enum DiscImageType: Equatable, Sendable {
    case folder
    case mac
    case iso9660
    case playStation(String)
    case unknown

    static let descriptors: Set<String> = ["cue", "ccd", "m3u", "m3u8", "toc", "gdi", "nrg",
                                          "pbp", "mds", "cso", "zso", "isz", "dax"]
    static let signatureRequired: Set<String> = ["ecm", "cso", "zso", "pbp", "isz", "dax"]
    private static let rawExtensions: Set<String> = ["bin", "img", "mdf", "raw", "2352", "2448"]

    static func detect(_ url: URL, requireContainerSignature: Bool = false) throws -> Self {
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { return .folder }
        let suffix = url.pathExtension.lowercased()
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let prefix = try file.read(upToCount: 16) ?? Data()

        if prefix.starts(with: "MComprHD".utf8) { return .playStation("chd") }
        if prefix.starts(with: [0x45, 0x43, 0x4D, 0]) { return .playStation("ecm") }
        if prefix.starts(with: [0, 0x50, 0x42, 0x50]) { return .playStation("pbp") }
        if prefix.starts(with: "CISO".utf8) { return .playStation("cso") }
        if prefix.starts(with: "ZISO".utf8) { return .playStation("zso") }
        if prefix.starts(with: "IsZ!".utf8) { return .playStation("isz") }
        if prefix.starts(with: [68, 65, 88, 0]) { return .playStation("dax") }
        if requireContainerSignature && signatureRequired.contains(suffix) { return .unknown }
        let bytes = prefix + (try file.read(upToCount: 42_000 - prefix.count) ?? Data())

        func matches(_ signature: String, at offset: Int) -> Bool {
            let end = offset + signature.utf8.count
            return end <= bytes.count && bytes[offset..<end].elementsEqual(signature.utf8)
        }
        let apm = [512, 2048].contains { matches("PM", at: $0) }
        if apm || (matches("ER", at: 0) && [512, 2048].contains(Int(bytes.readUInt16BE(at: 2) ?? 0))) {
            return .mac
        }
        if Self.hasStandaloneHFSHeader(bytes, fileSize: try file.seekToEnd()) { return .mac }
        let cookedISO = matches("CD001", at: 16 * 2048 + 1)
        let rawISO = [(2352, 16), (2352, 24), (2448, 16), (2448, 24), (2336, 8)]
            .contains { matches("CD001", at: 16 * $0.0 + $0.1 + 1) }
        // Saturn discs can have a generic ISO 9660 filesystem as well as a boot header.
        let saturnSignature = "SEGA SEGASATURN "
        if matches(saturnSignature, at: 0) { return .playStation("iso") }
        if [16, 24, 8].contains(where: { matches(saturnSignature, at: $0) }) {
            return .playStation("bin")
        }
        if cookedISO || rawISO,
           let report = try? PlayStationInspector.inspect(url, chdLibrary: nil, companions: .init(), detectedFormat: "iso") {
            if report.bootPath != nil || !report.regions.isEmpty { return .playStation(cookedISO ? "iso" : "bin") }
            return .iso9660
        }
        if matches("[CloneCD]", at: 0) { return .playStation("ccd") }
        if matches("#EXTM3U", at: 0) { return .playStation("m3u") }
        if descriptors.contains(suffix) || rawExtensions.contains(suffix) && suffix != "img" ||
            ["chd", "ecm"].contains(suffix) { return .playStation(suffix) }
        if ["toast", "cdr", "dmg"].contains(suffix) { return .mac }
        return .unknown
    }

    static func hasStandaloneHFSHeader(_ bytes: Data, fileSize: UInt64) -> Bool {
        let offset = 1024
        guard fileSize >= 1536, bytes.count >= 1536 else { return false }
        switch bytes.readUInt16BE(at: offset) {
        case 0x4244:
            let blocks = UInt64(bytes.readUInt16BE(at: offset + 18) ?? 0)
            let blockSize = UInt64(bytes.readUInt32BE(at: offset + 20) ?? 0)
            let allocationStart = UInt64(bytes.readUInt16BE(at: offset + 28) ?? 0) * 512
            return blocks > 0 && blockSize >= 512 && blockSize.isMultiple(of: 512) &&
                allocationStart >= 1536 && allocationStart <= fileSize &&
                blocks <= (fileSize - allocationStart) / blockSize
        case 0x482B, 0x4858:
            let blockSize = UInt64(bytes.readUInt32BE(at: offset + 40) ?? 0)
            let blocks = UInt64(bytes.readUInt32BE(at: offset + 44) ?? 0)
            return blockSize >= 512 && blockSize.nonzeroBitCount == 1 && blocks > 0 &&
                blocks <= fileSize / blockSize
        default:
            return false
        }
    }
}
