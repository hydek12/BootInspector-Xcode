import Foundation
import Testing
@testable import BootInspector

struct Mac68KBootTests {
    @Test func verifiesClassicBootBlocksWithoutPowerPCFiles() throws {
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        let offset = 8 * 512
        var image = DiscFixture.macImage(bootFile: false)
        image.replaceSubrange(offset..<(offset + 3), with: [0x4c, 0x4b, 0x60])
        image.replaceSubrange((offset + 10)..<(offset + 17), with: [6] + Array("System".utf8))
        image.replaceSubrange((offset + 26)..<(offset + 33), with: [6] + Array("Finder".utf8))
        image[offset + 138] = 0x4e
        let report = try DiskImageInspector.inspect(url: fixture.write("68k.iso", image))
        #expect(report.has68KBootFiles)
        #expect(!report.isBootablePPC)
        #expect(report.partitions.first?.startup68K?.name == "System Folder")

        image[offset + 138] = 0
        let emptyCode = try DiskImageInspector.inspect(url: fixture.write("empty-boot.iso", image))
        #expect(!emptyCode.has68KBootFiles)

        image[offset + 138] = 0x4e
        image[offset + 1024 + 95] = 43
        let staleBlessing = try DiskImageInspector.inspect(url: fixture.write("stale-blessing.iso", image))
        #expect(!staleBlessing.has68KBootFiles)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOOTINSPECTOR_68K_DONOR"] != nil))
    func acceptsSystem753ToastDonor() throws {
        let env = ProcessInfo.processInfo.environment
        let donor = URL(fileURLWithPath: try #require(env["BOOTINSPECTOR_68K_DONOR"]))
        let report = try DiskImageInspector.inspect(url: donor)
        #expect(report.has68KBootFiles)
        #expect(report.partitions.first(where: { $0.type == "Apple_HFS" })?.startup68K?.id == 475)
        if let original = env["BOOTINSPECTOR_68K_BRIDGE"] {
            let fixture = try DiscFixture()
            defer { fixture.remove() }
            let target = fixture.folder.appendingPathComponent("hybrid.iso")
            try MacHybridImage.build(source: URL(fileURLWithPath: original), donor: donor, destination: target)
            let hybrid = try DiskImageInspector.inspect(url: target)
            #expect(hybrid.hasISO9660 && hybrid.hasUDF && hybrid.has68KBootFiles)
            #expect(hybrid.partitions.first(where: { $0.type == "Apple_HFS" })?.byteSize == 256_000_000)
        }
    }
}
