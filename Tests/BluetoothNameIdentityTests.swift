import Foundation

@main
struct BluetoothNameIdentityTests {
    static func main() {
        let header: [UInt8] = [0x06, 0x00, 0x03, 0x01, 0x80]
        let address: [UInt8] = [0xbc, 0x9a, 0x78, 0x56, 0x34, 0x12]
        let cod: [UInt8] = [0x04, 0x04, 0x20]
        let expected = "12-34-56-78-9A-BC"
        let packet = header + address + cod
        precondition(BluetoothNameIdentity.swiftPairAddress(Data(packet)) == expected)
        for length in 0..<packet.count {
            precondition(BluetoothNameIdentity.swiftPairAddress(Data(packet.prefix(length))) == nil)
        }
        for i in header.indices {
            var changed = packet
            changed[i] ^= 0x01
            precondition(BluetoothNameIdentity.swiftPairAddress(Data(changed)) == nil)
        }
        for filler: UInt8 in [0x00, 0xff] {
            let emptyAddress = header + Array(repeating: filler, count: 6) + cod
            precondition(BluetoothNameIdentity.swiftPairAddress(Data(emptyAddress)) == nil)
        }
        for marker: UInt8 in [0xfe, 0xff] {
            let eui = Data([0xbc, 0x9a, 0x78, marker, 0xff, 0x56, 0x34, 0x12])
            precondition(BluetoothNameIdentity.systemIDAddress(eui) == expected)
            precondition(BluetoothNameIdentity.systemIDAddress(Data(eui.reversed())) != expected)
        }
        precondition(BluetoothNameIdentity.systemIDAddress(Data(repeating: 1, count: 8)) == nil)
        precondition(BluetoothNameIdentity.systemIDAddress(Data()) == nil)
        let peers = [ClassicNameLookup.Result(id: expected, name: "手机"),
                     ClassicNameLookup.Result(id: "12-34-56-00-00-01", name: "另一台手机")]
        precondition(ClassicNameLookup.name(for: [expected], in: peers) == "手机")
        precondition(ClassicNameLookup.name(for: [], in: peers) == nil)
        precondition(ClassicNameLookup.name(for: [expected, peers[1].id], in: peers) == nil)
        precondition(ClassicNameLookup.name(for: ["12-34-56-00-00-02"], in: peers) == nil)
        print("名称匹配测试通过")
    }
}
