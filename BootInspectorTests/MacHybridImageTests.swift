import Foundation
import Testing
import CryptoKit
@testable import BootInspector

struct MacHybridImageTests {
    @Test func rejectsImagesWithoutTheRequiredBridgeLayout() throws {
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        let source = try fixture.write("not-a-bridge.iso", Data(count: 512 * 2048))
        let donor = try fixture.write("not-a-donor.iso", Data(count: 128 * 1024))
        let output = fixture.folder.appendingPathComponent("output.iso")
        #expect(throws: MacHybridImage.Failure.self) {
            try MacHybridImage.build(source: source, donor: donor, destination: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOOTINSPECTOR_HYBRID_SOURCE"] != nil))
    func reproducesTheVerifiedAnthologyFixture() throws {
        let variables = ProcessInfo.processInfo.environment
        let source = URL(fileURLWithPath: try #require(variables["BOOTINSPECTOR_HYBRID_SOURCE"]))
        let donor = URL(fileURLWithPath: try #require(variables["BOOTINSPECTOR_HYBRID_DONOR"]))
        let expected = try #require(variables["BOOTINSPECTOR_HYBRID_EXPECTED_SHA256"])
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        let output = fixture.folder.appendingPathComponent("hybrid.iso")
        try MacHybridImage.build(source: source, donor: donor, destination: output)
        let report = try DiskImageInspector.inspect(url: output)
        #expect(report.hasApplePartitionMap && report.hasISO9660 && report.hasUDF)
        #expect(report.partitions.contains { $0.type == "Apple_HFS" && $0.byteOffset < 2_097_152 })
        let file = try FileHandle(forReadingFrom: output)
        defer { try? file.close() }
        var digest = SHA256()
        while let bytes = try file.read(upToCount: 4 * 1024 * 1024), !bytes.isEmpty {
            digest.update(data: bytes)
        }
        #expect(digest.finalize().map { String(format: "%02x", $0) }.joined() == expected)
    }
}
