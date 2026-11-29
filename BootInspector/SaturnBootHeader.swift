import Foundation

nonisolated struct SaturnBootHeader: Sendable {
    let title: String
    let productCode: String
    let version: String
    let releaseDate: String
    let discNumber: String
    let regions: [String]

    init?(_ sector: Data) {
        guard sector.count >= 256, sector.prefix(16) == Data("SEGA SEGASATURN ".utf8) else { return nil }
        func field(_ range: Range<Int>) -> String {
            String(decoding: sector[range].prefix { $0 != 0 }, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        title = field(0x60..<0xD0)
        productCode = field(0x20..<0x2A)
        version = field(0x2A..<0x30)
        releaseDate = field(0x30..<0x38)
        discNumber = field(0x38..<0x40)
        let names: [Character: String] = [
            "J": "Japan", "T": "Asia (NTSC)", "U": "North America", "E": "Europe",
            "K": "Korea", "A": "Asia (PAL)", "B": "Central/South America (NTSC)",
            "L": "Central/South America (PAL)"
        ]
        let area = field(0x40..<0x4A).filter { !$0.isWhitespace }
        regions = area.isEmpty ? ["Unknown"] : area.map { names[$0] ?? "Unknown area code \($0)" }
    }
}
