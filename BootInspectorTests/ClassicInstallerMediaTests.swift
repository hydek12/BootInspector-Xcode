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
}
