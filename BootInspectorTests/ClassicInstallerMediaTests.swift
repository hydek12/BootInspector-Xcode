import Foundation
import Testing
@testable import BootInspector

struct ClassicInstallerMediaTests {
    @Test func recognizesAnthologyEditionsAndMatchesTheirMounts() throws {
        let original = try #require(AnthologyDisc(volumeID: "MAC_OS_ANTHOLOGY__99_DISK_1"))
        let later = try #require(AnthologyDisc(volumeID: "mac_os_anthology__00_disk_1   "))
        #expect(original.mountedName == "Mac OS Anthology '99 Disk 1")
        #expect(later.mountedName == "Mac OS Anthology '00 Disk 1")
        func mounted(_ name: String) -> URL {
            URL(fileURLWithPath: "/Volumes/" + name, isDirectory: true)
        }
        #expect(original.matchesMount(mounted(original.mountedName)))
        #expect(later.matchesMount(mounted(later.mountedName + " 1")))
        #expect(!later.matchesMount(mounted(original.mountedName)))
        #expect(!later.matchesMount(mounted(later.mountedName + " Backup")))
        for edition in ["99", "00", "01"] {
            for disc in 1...9 {
                let identified = AnthologyDisc(volumeID: "MAC_OS_ANTHOLOGY__\(edition)_DISK_\(disc)")
                #expect(identified?.mountedName == "Mac OS Anthology '\(edition) Disk \(disc)")
            }
        }
        #expect(AnthologyDisc(volumeID: "MAC_OS_ANTHOLOGY__00_DISK_10") == nil)
        #expect(AnthologyDisc(volumeID: "OTHER_MAC_OS_INSTALLER") == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOOTINSPECTOR_ANTHOLOGY_FIXTURES"] != nil))
    func catalogsAnthologyDiscsAndPreparesInstallerMedia() throws {
        let samples = try #require(ProcessInfo.processInfo.environment["BOOTINSPECTOR_ANTHOLOGY_FIXTURES"])
            .split(separator: "|")
        #expect(samples.count == 4 || samples.count == 6)
        guard samples.count == 4 || samples.count == 6 else { return }
        let releases = ["7.6.1", "Mac OS 8.5", "Mac OS 9.1"]
        let languages = ["US English", "US English", "German"]
        for index in 0..<(samples.count / 2) {
            let release = releases[index]
            let language = languages[index]
            let image = URL(fileURLWithPath: String(samples[index * 2]))
            let mount = URL(fileURLWithPath: String(samples[index * 2 + 1]), isDirectory: true)
            let report = try DiskImageInspector.inspect(url: image)
            #expect(report.hasISO9660 && report.hasUDF && !report.hasApplePartitionMap)
            let disc = try #require(AnthologyDisc(volumeID: report.isoVolumeID))
            #expect(disc.matchesMount(mount))
            let catalog = try MacInstallerCatalog.scan(mount)
            let entry = try #require(catalog.entries.first { $0.release == release && $0.language == language })
            #expect(entry.canBuildOptical)
            if index > 0 {
                let fixture = try DiscFixture()
                defer { fixture.remove() }
                let prepared = try ClassicInstallerMedia.prepare([entry], in: fixture.folder)
                let sourceFolder = entry.folder.lastPathComponent
                let outputFolder = prepared.appendingPathComponent("\(release)/\(sourceFolder)")
                let outputs = try FileManager.default.contentsOfDirectory(at: outputFolder, includingPropertiesForKeys: nil)
                let output = try #require(outputs.first)
                let installerReport = try DiskImageInspector.inspect(url: output)
                #expect(installerReport.partitions.contains { $0.type == "Apple_HFS" })
                if index == 2 {
                    let update = try #require(catalog.entries.first { $0.release == "Mac OS 9.1 Update" })
                    #expect(!update.canBuildOptical)
                }
            }
        }
    }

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

    @MainActor
    @Test func localizedOpticalInstallerRetainsAccessToItsLauncherFolder() {
        let volume = URL(fileURLWithPath: "/Volumes/German Installer", isDirectory: true)
        let mount = MacInstallerMount(volume: volume)
        let german = MacInstallerCatalog.Entry(release: "Mac OS 9.1", language: "German", folder: volume, media: [])
        let folder = mount.exportFolder(for: german)
        #expect(folder == volume.appendingPathComponent("Mac OS 9.1", isDirectory: true))
        #expect(mount.installerFolder(granted: volume, exporting: folder) == folder)
        #expect(mount.installerFolder(granted: folder, exporting: folder) == folder)
        #expect(mount.installerFolder(granted: volume.appendingPathComponent("CD Extras"), exporting: folder) == nil)
    }

    @Test func identifiesInstallersThatRequirePowerPC() {
        #expect(!MacInstallerOpticalImage.requiresPowerPC("7.6.1"))
        #expect(!MacInstallerOpticalImage.requiresPowerPC("Mac OS 8.1"))
        #expect(MacInstallerOpticalImage.requiresPowerPC("Mac OS 8.5"))
        #expect(MacInstallerOpticalImage.requiresPowerPC("Mac OS 8.5.1 Update"))
        #expect(MacInstallerOpticalImage.requiresPowerPC("Mac OS 9.1"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOOTINSPECTOR_OPTICAL_DONORS"] != nil))
    func recognizes68KAndPowerPCOpticalDonorStartupVolumes() throws {
        let paths = try #require(ProcessInfo.processInfo.environment["BOOTINSPECTOR_OPTICAL_DONORS"])
            .split(separator: "|")
        #expect(paths.count == 2 || paths.count == 3)
        for (index, path) in paths.enumerated() {
            let donor = URL(fileURLWithPath: String(path))
            let fileSize = try #require(donor.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            let layout = try MacInstallerOpticalImage.donorLayout(donor)
            #expect(layout.start + layout.length <= UInt64(fileSize))
            #expect(layout.outputSize.isMultiple(of: 2048))
            #expect(layout.outputSize >= UInt64(fileSize) && layout.outputSize - UInt64(fileSize) < 2048)
            if index == 0 {
                #expect(throws: MacHybridImage.Failure.self) {
                    try MacInstallerOpticalImage.donorLayout(donor, release: "Mac OS 8.5")
                }
            } else {
                _ = try MacInstallerOpticalImage.donorLayout(donor, release: "Mac OS 8.5")
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOOTINSPECTOR_85_EXPORT_FIXTURE"] != nil))
    func buildsOpticalExportWithRetail85Donor() throws {
        let paths = try #require(ProcessInfo.processInfo.environment["BOOTINSPECTOR_85_EXPORT_FIXTURE"])
            .split(separator: "|").map { URL(fileURLWithPath: String($0)) }
        try #require(paths.count == 3)
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        let output = fixture.folder.appendingPathComponent("Mac OS 8.5 - US English.iso")
        try MacInstallerOpticalImage.build(donor: paths[0], installer: paths[1], release: "Mac OS 8.5",
                                           language: "US English", destination: output, mountedInstaller: paths[2])
        let report = try DiskImageInspector.inspect(url: output)
        #expect(report.isBootablePPC)
        #expect(report.fileSize.isMultiple(of: 2048))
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
