import Foundation
import Testing
@testable import BootInspector

struct BootInspectorTests {
    @MainActor
    @Test func zeroEntryPartitionMapReportsWithoutCrashing() throws {
        var bytes = Data(count: 2048)
        bytes[512] = 0x50
        bytes[513] = 0x4d
        let image = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("img")
        try bytes.write(to: image, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: image) }

        let report = try DiskImageInspector.inspect(url: image)

        #expect(report.hasApplePartitionMap)
        #expect(report.partitions.isEmpty)
        #expect(!report.isBootablePPC)
    }
}
