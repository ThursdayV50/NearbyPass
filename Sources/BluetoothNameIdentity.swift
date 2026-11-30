import Foundation

/// Normalize only a complete address explicitly supplied by the device.
enum BluetoothNameIdentity {
    private static func address(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 6, bytes.contains(where: { $0 != 0 }),
              bytes.contains(where: { $0 != 0xff }) else { return nil }
        return bytes.map { String(format: "%02X", $0) }.joined(separator: "-")
    }

    // Microsoft Swift Pair, BR/EDR-only sub-scenario. CoreBluetooth strips the AD length and type.
    static func swiftPairAddress(_ manufacturerData: Data) -> String? {
        let bytes = Array(manufacturerData)
        guard bytes.count >= 14, bytes.starts(with: [0x06, 0x00, 0x03, 0x01, 0x80]) else { return nil }
        return address(Array(bytes[5..<11].reversed()))
    }

    // GATT System ID (2A23) is little-endian. Some devices embed their EUI-48 in the legacy layout.
    static func systemIDAddress(_ data: Data) -> String? {
        let bytes = Array(data.reversed())
        guard bytes.count == 8, bytes[3] == 0xff, bytes[4] == 0xfe || bytes[4] == 0xff else { return nil }
        return address(Array(bytes.prefix(3) + bytes.suffix(3)))
    }
}
