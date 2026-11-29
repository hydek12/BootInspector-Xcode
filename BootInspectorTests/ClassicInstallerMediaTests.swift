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
}
