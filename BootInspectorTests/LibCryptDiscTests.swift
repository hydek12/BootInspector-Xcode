import Foundation
import Testing
@testable import BootInspector

struct LibCryptDiscTests {
    @Test func inspectsProtectedDiscAndSidecarTogether() throws {
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        let image = try fixture.write("protected.iso", DiscFixture.playStationISO())
        let catalog = try PlayStationCatalog(url: fixture.write("gamedb.yaml", """
        SLES-12345:
          name: "LibCrypt integration fixture"
          libcrypt: true
        """))
        let baseline = try PlayStationInspector.inspect(image)
        #expect(baseline.bootValid)
        #expect(PlayStationTools.assess(baseline, gameDB: catalog, dat: nil).libCrypt.contains("SBI missing"))
        _ = try fixture.write("protected.sbi", Data([0x53, 0x42, 0x49, 0, 3, 4, 5, 2, 0, 0, 0]))
        let protected = try PlayStationInspector.inspect(image)
        #expect(protected.sbi == .valid(1))
        #expect(PlayStationTools.assess(protected, gameDB: catalog, dat: nil).libCrypt.contains("SBI structure valid"))
    }

    @Test(.enabled(if: externalFixtureConfigured))
    func checksKnownDiscAgainstDuckStationCatalog() throws {
        let environment = ProcessInfo.processInfo.environment
        let image = URL(fileURLWithPath: try #require(environment["BOOTINSPECTOR_LIBCRYPT_DISC"]))
        let database = URL(fileURLWithPath: try #require(environment["BOOTINSPECTOR_LIBCRYPT_GAMEDB"]))
        let serial = try #require(environment["BOOTINSPECTOR_LIBCRYPT_SERIAL"])
        let expected = try #require(environment["BOOTINSPECTOR_LIBCRYPT_EXPECTED"])
        try #require(["protected", "unprotected"].contains(expected))
        let catalog = try PlayStationCatalog(url: database)
        let report = try PlayStationInspector.inspect(image)
        #expect(report.bootValid)
        #expect(report.serial == serial)
        let entry = try #require(catalog.discs[serial])
        let status = PlayStationTools.assess(report, gameDB: catalog, dat: nil)
        #expect(entry.libCrypt == (expected == "protected"))
        if expected == "protected" {
            guard case .valid(let count) = report.sbi else {
                Issue.record("The protected reference disc requires a same-name, independently verified SBI.")
                return
            }
            #expect(count > 0)
            #expect(status.libCrypt.contains("SBI structure valid"))
            let withoutSidecar = try PlayStationInspector.inspect(image, companions: .init())
            #expect(withoutSidecar.sbi == .missing)
            #expect(PlayStationTools.assess(withoutSidecar, gameDB: catalog, dat: nil).libCrypt.hasPrefix("Catalog flags LibCrypt"))
        } else {
            #expect(status.libCrypt.contains("no LibCrypt flag"))
        }
    }
}

private nonisolated var externalFixtureConfigured: Bool {
    ProcessInfo.processInfo.environment["BOOTINSPECTOR_LIBCRYPT_DISC"] != nil
}
