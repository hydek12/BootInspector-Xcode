import Foundation
import Testing
@testable import BootInspector

struct ClassicInstallerMediaTests {
    @Test func adcOverlappingCopyAndTruncation() throws {
        let encoded = Data([0x80, 0x41, 0x04, 0x00])
        #expect(try ClassicInstallerMedia.adc(encoded, size: 5) == Data(repeating: 0x41, count: 5))
        #expect(throws: ClassicInstallerMedia.Failure.self) {
            try ClassicInstallerMedia.adc(Data(encoded.dropLast()), size: 5)
        }
        #expect(throws: ClassicInstallerMedia.Failure.self) {
            try ClassicInstallerMedia.adc(encoded, size: 4)
        }
    }

    @Test func diskCopyPreservesDataAndChecksChecksum() throws {
        let size = 819_200
        var image = Data(repeating: 0, count: 84 + size)
        image.replaceSubrange(64..<68, with: [0, 12, 128, 0])
        image[82] = 1
        #expect(try ClassicInstallerMedia.rawFloppy(image)?.count == size)
        image[84] = 1
        #expect(throws: ClassicInstallerMedia.Failure.self) {
            try ClassicInstallerMedia.rawFloppy(image)
        }
    }

    @Test func preparedInstallerUsesReleaseAndLanguageInFilename() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("US-US English", isDirectory: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: false)
        let source = input.appendingPathComponent("006-0299.img")
        let sample = Data(repeating: 0x22, count: 512)
        try sample.write(to: source)
        let entry = MacInstallerCatalog.Entry(release: "7.5.3", language: "US English", folder: input, media: [source])
        let output = try ClassicInstallerMedia.prepare([entry], in: root)
        let prepared = output.appendingPathComponent("7.5.3/US-US English/System 7.5.3 - US English.img")
        #expect(try Data(contentsOf: prepared) == sample)
        #expect(try Data(contentsOf: source) == sample)
    }

    @Test func readsOnlyTheNDIFHeaderForExportPreflight() throws {
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        var image = Data(repeating: 0, count: 4096)
        image.replaceSubrange(1024..<1026, with: "H+".utf8)
        let source = try fixture.write("source.img", image)
        var map = Data(repeating: 0, count: 152)
        map[1] = 12
        map[71] = 8
        map[75] = 8
        map[127] = 2
        map[131] = 2
        map[137 + 1] = 16
        map[142] = 8
        map[143] = 255
        let header = try fixture.write("header.bin", Data())
        let handle = try FileHandle(forWritingTo: header)
        try ClassicInstallerMedia.writeNDIF(source, map: map, to: handle, headerOnly: true)
        try handle.close()
        let bytes = try Data(contentsOf: header)
        #expect(bytes.count == 1536)
        #expect(ClassicInstallerMedia.isHFSPlusHeader(bytes.subdata(in: 1024..<1150)))
    }

    @MainActor
    @Test func installerAccessAcceptsMountedRootOrSoftwareInstallersOnly() {
        let volume = URL(fileURLWithPath: "/Volumes/Example Installer", isDirectory: true)
        let mount = MacInstallerMount(volume: volume)
        let folder = volume.appendingPathComponent("Software Installers", isDirectory: true)
        #expect(mount.installerFolder(granted: volume) == folder)
        #expect(mount.installerFolder(granted: folder) == folder)
        #expect(mount.installerFolder(granted: volume.appendingPathComponent("CD Extras")) == nil)
        #expect(mount.installerFolder(granted: URL(fileURLWithPath: "/Volumes/Other/Software Installers")) == nil)
    }

    @Test func blocksUpdateOnlyCatalogEntriesAsPrimaryOpticalInstallers() throws {
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        let image = try fixture.write("installer.img", Data(count: 512))
        let update = MacInstallerCatalog.Entry(release: "7.5.5 Update", language: "US English",
                                               folder: fixture.folder, media: [image])
        let international = MacInstallerCatalog.Entry(release: "7.6.1", language: "International",
                                                      folder: fixture.folder, media: [image])
        #expect(!update.canBuildOptical)
        #expect(international.canBuildOptical)
        #expect(throws: MacHybridImage.Failure.self) {
            try ClassicInstallerMedia.prepare([update], in: fixture.folder, opticalDonor: image)
        }
        #expect(FileManager.default.fileExists(atPath: try ClassicInstallerMedia.prepare([update], in: fixture.folder).path))
    }
}
