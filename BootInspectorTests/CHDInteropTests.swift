import Foundation
import Testing
@testable import BootInspector

struct CHDInteropTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOOTINSPECTOR_SATURN_MP3_CUE"] != nil))
    func convertsRealSaturnMP3CueWithBundledHelpers() throws {
        let sourcePath = try #require(ProcessInfo.processInfo.environment["BOOTINSPECTOR_SATURN_MP3_CUE"])
        let source = URL(fileURLWithPath: sourcePath)
        let binaries = try #require(Bundle.main.executableURL?.deletingLastPathComponent())
        let library = try #require(Bundle.main.privateFrameworksURL?.appendingPathComponent("libchdr.dylib"))
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        let output = try CueConversion.export(cue: source, to: fixture.folder,
                                              ffmpeg: binaries.appendingPathComponent("ffmpeg"),
                                              chdman: binaries.appendingPathComponent("chdman"))
        let stem = source.deletingPathExtension().lastPathComponent
        let cue = try PlayStationInspector.inspect(output.appendingPathComponent(source.lastPathComponent))
        let chd = try PlayStationInspector.inspect(output.appendingPathComponent(stem + ".chd"), chdLibrary: library)
        let before = try PlayStationInspector.inspect(source)
        let boot = try #require(before.saturn)
        #expect(cue.saturn?.productCode == boot.productCode)
        #expect(chd.saturn?.productCode == boot.productCode)
        #expect(cue.tracks.count == 2 && chd.tracks.count == 2)
        let originalDataHash = try #require(PlayStationInspector.trackHashes(before)[1])
        #expect(try PlayStationInspector.trackHashes(cue)[1] == originalDataHash)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOOTINSPECTOR_VERIFY_CHDMAN"] == "1"))
    func comparesMixedModeCHDAgainstChdman() throws {
        let fixture = try DiscFixture()
        defer { fixture.remove() }
        let binaries = try #require(Bundle.main.executableURL?.deletingLastPathComponent())
        let tool = binaries.appendingPathComponent("chdman")
        let library = try #require(Bundle.main.privateFrameworksURL?.appendingPathComponent("libchdr.dylib"))
        let iso = DiscFixture.playStationISO()
        _ = try fixture.write("data.bin", DiscFixture.raw(iso))
        let audio = Data((0..<(160 * 2352)).map { UInt8(truncatingIfNeeded: $0 * 3 + $0 / 2352) })
        _ = try fixture.write("audio.bin", audio)
        let source = try fixture.write("source.cue", """
        FILE "data.bin" BINARY
          TRACK 01 MODE2/2352
            INDEX 01 00:00:00
        FILE "audio.bin" BINARY
          TRACK 02 AUDIO
            INDEX 00 00:00:00
            INDEX 01 00:02:00
        """)
        let chd = fixture.folder.appendingPathComponent("generated.chd")
        let extracted = fixture.folder.appendingPathComponent("extracted.cue")
        func toolRun(_ arguments: [String]) throws {
            try PlayStationInspector.runCHDTool(tool, arguments: arguments, in: fixture.folder)
        }
        try toolRun(["createcd", "-i", source.path, "-o", chd.path])
        try toolRun(["verify", "-i", chd.path])
        try toolRun(["extractcd", "-i", chd.path, "-o", extracted.path, "-sb"])
        let native = try PlayStationInspector.inspect(chd, chdLibrary: library)
        let reference = try PlayStationInspector.inspect(extracted)
        #expect(native.bootValid)
        #expect(native.serial == "SLES-12345")
        #expect(native.serial == reference.serial)
        #expect(native.tracks.map(\.type) == reference.tracks.map(\.type))
        #expect(native.tracks.count == 2)
        #expect(native.tracks.last?.pregap == 150)
        let nativeHashes = try PlayStationInspector.trackHashes(native)
        #expect(nativeHashes.count == 2)
        #expect(nativeHashes == (try PlayStationInspector.trackHashes(reference)))

        // chdman can edit metadata only in an uncompressed writable CHD.
        let mixedCHD = fixture.folder.appendingPathComponent("mixed.chd")
        try toolRun(["createcd", "-c", "none", "-i", source.path, "-o", mixedCHD.path])
        try toolRun(["addmeta", "-i", mixedCHD.path, "-t", "CHT2", "-ix", "1", "-vt",
                     "TRACK:2 TYPE:AUDIO SUBTYPE:NONE FRAMES:160 PREGAP:150 PGTYPE:VMODE2_RAW PGSUB:NONE POSTGAP:0"])
        let mixed = try PlayStationInspector.inspect(mixedCHD, chdLibrary: library)
        #expect(mixed.bootValid)
        #expect(mixed.tracks.last?.storedByteCount == nil)
        let dataHash = try #require(nativeHashes[1])
        #expect(try PlayStationInspector.trackHashes(mixed) == [1: dataHash])

        var broken = try Data(contentsOf: chd)
        let metadataOffset = broken[48..<56].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let next = Int(metadataOffset) + 8
        DiscFixture.put(metadataOffset, in: &broken, at: next, count: 8)
        let malformed = try fixture.write("malformed.chd", broken)
        #expect(throws: PlayStationInspector.InspectionError.self) {
            try PlayStationInspector.inspect(malformed, chdLibrary: library)
        }
    }
}
