import Foundation

/// Clean-room CRC-16-CCITT (XMODEM: polynomial 0x1021, initial value 0x0000,
/// non-reflected, no final XOR) used by the Samsung Galaxy Buds SPP wire protocol.
public enum CRC16: Sendable {
    private static let table: [UInt16] = (0..<256).map { index in
        var crc = UInt16(index) << 8
        for _ in 0..<8 {
            if (crc & 0x8000) != 0 {
                crc = (crc << 1) ^ 0x1021
            } else {
                crc <<= 1
            }
        }
        return crc
    }

    /// Computes CRC-16-CCITT over an arbitrary byte sequence.
    public static func ccitt(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0x0000
        for byte in data {
            let tableIndex = Int(((crc >> 8) ^ UInt16(byte)) & 0xFF)
            crc = table[tableIndex] ^ (crc << 8)
        }
        return crc
    }

    /// Computes CRC-16-CCITT over `[messageId] + payload`, matching the Samsung SPP checksum scope.
    public static func ccitt(messageId: UInt8, payload: Data) -> UInt16 {
        var crc: UInt16 = 0x0000
        let firstIndex = Int(((crc >> 8) ^ UInt16(messageId)) & 0xFF)
        crc = table[firstIndex] ^ (crc << 8)

        for byte in payload {
            let tableIndex = Int(((crc >> 8) ^ UInt16(byte)) & 0xFF)
            crc = table[tableIndex] ^ (crc << 8)
        }
        return crc
    }
}
