import CryptoKit
import Foundation
import Testing
@testable import BootInspector

struct CloneCDScramblingTests {
    @Test func usesCDROMSequenceWithoutChangingSyncOrSubchannels() {
        var sector = Data(count: 2448)
        CDSectorScrambling.toggle(&sector, stride: 2448)
        #expect(sector.prefix(12) == Data(count: 12))
        #expect(Array(sector[12..<20]) == [1, 128, 0, 96, 0, 40, 0, 30])
        #expect(sector.suffix(96) == Data(count: 96))
        CDSectorScrambling.toggle(&sector, stride: 2448)
        #expect(sector == Data(count: 2448))
    }

    @Test func readsScrambledDataWithoutChangingAudioOrSource() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ccd = directory.appendingPathComponent("Disc.ccd")
        let img = directory.appendingPathComponent("Disc.img")
        try """
        [Disc]
        DataTracksScrambled=1
        [TRACK 1]
        MODE=1
        INDEX 1=0
        [TRACK 2]
        MODE=0
        INDEX 1=17
        """.write(to: ccd, atomically: true, encoding: .utf8)

        var data = Data(count: 17 * 2352)
        data.replaceSubrange(16..<32, with: "SEGA SEGASATURN ".utf8)
        let digest = Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
        CDSectorScrambling.toggle(&data, stride: 2352)
        data.append(Data(count: 2352))
        try data.write(to: img)

        let report = try PlayStationInspector.inspect(ccd)
        #expect(report.saturn != nil)
        #expect(report.tracks.map(\.scrambled) == [true, false])
        #expect(try PlayStationInspector.trackHashes(report)[1] == digest)
        #expect(try Data(contentsOf: img) == data)
    }
}
