import Foundation
import Testing
@testable import BootInspector

struct FirmwareProfileTests {
    @Test func beetleRequiresExactRegionalFirmwareOrTheVerifiedPSPAlternative() {
        func firmware(_ hash: String, _ region: String) -> PlayStationTools.BIOS {
            .init(file: URL(fileURLWithPath: "/fixture.bin"), sha256: hash, model: "Test", region: region)
        }

        let pal = "Europe / PAL"
        let ntsc = "North America / NTSC-U/C"
        let pal5502 = firmware(PlayStationTools.alundraBIOS, pal)
        let psp = firmware(PlayStationTools.beetlePSP, "Region-free")
        let scph101 = firmware("aca9cbfa974b933646baad6556a867eca9b81ce65d8af343a7843f7775b9ffc8", ntsc)
        let beetle = PlayStationTools.FirmwareProfile.beetle
        #expect(beetle.matches(pal5502, region: pal))
        #expect(!beetle.matches(pal5502, region: ntsc))
        #expect(!beetle.matches(scph101, region: ntsc))
        #expect(beetle.matches(psp, region: pal))
        #expect(beetle.matches(psp, region: ntsc))
        #expect(PlayStationTools.FirmwareProfile.regional.matches(scph101, region: ntsc))
        #expect(!PlayStationTools.FirmwareProfile.alundra.matches(psp, region: pal))
    }
}
