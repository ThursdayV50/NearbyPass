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

        // system_profiler JSON 解析（已连接/未连接配对设备）
        let sampleJSON = """
        {
          "SPBluetoothDataType": [{
            "device_connected": [
              { "Xiaomi 15S Pro": { "device_address": "aa:bb:cc:11:22:33", "device_minorType": "MobilePhone" } },
              { "AirPods Pro": { "device_address": "aa:bb:cc:44:55:66", "device_minorType": "Headphones" } }
            ],
            "device_not_connected": [
              { "张三的设备": { "device_address": "11:22:33:44:55:66", "device_minorType": "Smartphone" } },
              { "MX Master 3S": { "device_address": "77:88:99:aa:bb:cc", "device_minorType": "Mouse" } }
            ]
          }]
        }
        """
        let parsed = ClassicNameLookup.parseSystemProfilerJSON(Data(sampleJSON.utf8))
        precondition(parsed.count == 4)
        precondition(parsed[0].id == "AA-BB-CC-11-22-33" && parsed[0].paired && parsed[0].connected && parsed[0].isPhone)
        precondition(parsed[1].id == "AA-BB-CC-44-55-66" && parsed[1].paired && parsed[1].connected && !parsed[1].isPhone && parsed[1].minorType == "Headphones")
        precondition(parsed[2].id == "11-22-33-44-55-66" && parsed[2].paired && !parsed[2].connected && parsed[2].isPhone)
        precondition(parsed[3].id == "77-88-99-AA-BB-CC" && parsed[3].paired && !parsed[3].isPhone && parsed[3].minorType == "Mouse")

        // 经典蓝牙设备分类：即使手机改了自定义名字，凭 CoD/minorType 仍判为随身；键鼠耳机判为外设
        precondition(DeviceClassifier.classifyClassic(name: "张三的设备", majorClass: 0x02) == .wearable)
        precondition(DeviceClassifier.classifyClassic(name: "张三的设备", minorType: "MobilePhone") == .wearable)
        precondition(DeviceClassifier.classifyClassic(name: "AirPods Pro", minorType: "Headphones") == .peripheral)
        precondition(DeviceClassifier.classifyClassic(name: "WH-1000XM5", majorClass: 0x04) == .peripheral)
        precondition(DeviceClassifier.classifyClassic(name: "MX Master 3S", minorType: "Mouse") == .peripheral)
        precondition(DeviceClassifier.classifyClassic(name: "Samsung S25") == .wearable)
        precondition(DeviceClassifier.classifyClassic(name: "iQOO 13") == .wearable)

        // BLE 噪声过滤：fe95 匿名米家信标不再误判为随身；Find My / AirPods / Windows PC 归为家居或外设；
        // 但 Apple Nearby Info (0x10) 与带手机名称的设备不会被误杀
        precondition(DeviceClassifier.classify(name: "未知设备 · 9F295147", serviceUUIDs: ["fe95"]) == .appliance)
        precondition(DeviceClassifier.classify(name: "Xiaomi 15", serviceUUIDs: ["fe95"]) == .wearable)
        precondition(DeviceClassifier.classify(name: "Xiaomi Smart Band 9", serviceUUIDs: ["fe95"]) == .wearable)
        precondition(DeviceClassifier.classify(name: "未知设备 · 22222222", serviceUUIDs: ["fdab"]) == .wearable)
        precondition(DeviceClassifier.classify(name: "未知设备 · 33333333", serviceUUIDs: ["fee0"]) == .wearable)
        precondition(DeviceClassifier.classify(name: "未知设备 · 11111111", serviceUUIDs: ["180d"]) == .wearable)
        precondition(DeviceClassifier.classify(name: "Apple Watch", serviceUUIDs: []) == .wearable)
        let findMy = Data([0x4c, 0x00, 0x12, 0x02, 0x00, 0x01])
        let airPods = Data([0x4c, 0x00, 0x07, 0x02, 0x01, 0x02])
        let nearbyInfo = Data([0x4c, 0x00, 0x10, 0x05, 0x01, 0x02, 0x03, 0x04, 0x05])
        let windowsPC = Data([0x06, 0x00, 0x01, 0x09, 0x20])
        let huamiBand = Data([0x57, 0x01, 0x00, 0x01])
        precondition(DeviceClassifier.classify(name: "未知设备 · AAAAAAAA", serviceUUIDs: [], manufacturerData: findMy) == .appliance)
        precondition(DeviceClassifier.classify(name: "未知设备 · BBBBBBBB", serviceUUIDs: [], manufacturerData: airPods) == .peripheral)
        precondition(DeviceClassifier.classify(name: "未知设备 · CCCCCCCC", serviceUUIDs: [], manufacturerData: nearbyInfo) == .unknown)
        precondition(DeviceClassifier.classify(name: "未知设备 · DDDDDDDD", serviceUUIDs: [], manufacturerData: windowsPC) == .peripheral)
        precondition(DeviceClassifier.classify(name: "未知设备 · EEEEEEEE", serviceUUIDs: [], manufacturerData: huamiBand) == .wearable)

        print("名称匹配、经典蓝牙解析与 BLE 噪声过滤测试通过")
    }
}
