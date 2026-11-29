import Foundation

nonisolated enum CDSectorScrambling {
    // ECMA-130: x^15 + x + 1, bit 0 shifted out first, initial register 1.
    private static let mask: [UInt8] = {
        var state: UInt16 = 1
        return (12..<2352).map { _ in
            var byte: UInt8 = 0
            for bit in 0..<8 {
                byte |= UInt8(state & 1) << bit
                let feedback = (state ^ (state >> 1)) & 1
                state = (state >> 1) | (feedback << 14)
            }
            return byte
        }
    }()

    static func toggle(_ data: inout Data, stride: Int) {
        guard stride >= 2352 else { return }
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for sector in 0..<(bytes.count / stride) {
                let start = sector * stride + 12
                for index in mask.indices { bytes[start + index] ^= mask[index] }
            }
        }
    }
}
