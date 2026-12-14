import Foundation

/// 设备类别。
///
/// 在场判定的前提是「设备跟着人走」。鼠标、键盘、台灯、插座这类设备不该进选择列表：
/// 键盘永远躺在桌上 = 永远在场，F3 于是永远不锁屏；邻居的插座广播也不该影响你的状态。
/// 所以这里按「能不能随身」把扫描到的设备分成四类，列表默认只给随身的那一类。
enum DeviceKind: String, Equatable {
    case wearable   = "随身"
    case peripheral = "外设"
    case appliance  = "家居"
    case unknown    = "其他"

    /// 是否适合用来判定在场
    var isPresenceCapable: Bool { self == .wearable }

    var badge: String { rawValue }
}

enum DeviceClassifier {

    // BLE 标准服务号，比较的是 CBUUID.uuidString.lowercased()
    // 16 位服务号在 CoreBluetooth 里就是 "1812" 这种短格式。
    private static let hidServices: Set<String> = ["1812"]
    private static let audioServices: Set<String> = [
        "1108", "110a", "110b", "110c", "110d", "110e",
        "1112", "111e", "111f", "1844", "1845",
    ]
    private static let bodyServices: Set<String> = [
        "1809",  // Health Thermometer
        "180d",  // Heart Rate
        "1813",  // Phone Alert Status
        "1814",  // Blood Pressure
        "1816",  // Cycling Speed and Cadence
        "1826",  // Fitness Machine
        "fee0",  // Huami / Amazfit / 小米手环 4–7
        "fdab",  // 小米可穿戴（Xiaomi Smart Band 8/9/10 等）
    ]
    private static let applianceServices: Set<String> = [
        "fe95",  // Xiaomi MiBeacon（米家传感器/灯泡/开关/门锁/体脂秤等）
        "feaa",  // Eddystone 信标
    ]

    private static let wearableWords: [String] = [
        "band", "watch", "手环", "手表", "腕表", "手錶", "手机",
        "phone", "iphone", "android", "xiaomi", "redmi", "poco",
        "huawei", "honor", "galaxy", "samsung", "pixel", "oneplus",
        "oppo", "reno", "vivo", "iqoo", "realme", "meizu", "nothing",
        "moto", "xperia", "nubia", "amazfit", "zepp", "garmin", "fitbit",
        "coros", "suunto", "keepb", "smart band", "mi band", "miband",
    ]

    private static let peripheralWords: [String] = [
        "mouse", "keyboard", "trackpad", "mago", "mchose", "logitech",
        "罗技", "razer", "雷蛇", "keychron", "妙控", "magic keyboard",
        "magic mouse", "airpods", "buds", "headset", "headphone", "耳机",
    ]

    private static let applianceWords: [String] = [
        "light", "lamp", "bulb", "plug", "socket", "switch", "sensor",
        "scale", "midea", "美的", "philips", "飞利浦", "lemesh", "mijia",
        "米家", "esp32", "magcooler", "u-ac", "znkzq", "sw0a04", "demo",
        "aircon", "空调", "灯泡", "插座", "体脂",
    ]

    /// 分类。判定顺序：标准服务号 → 名字关键词 → 已知家居/信标服务 → 厂商指纹噪声 → 未知。
    static func classify(
        name: String,
        serviceUUIDs: Set<String>,
        manufacturerData: Data? = nil
    ) -> DeviceKind {
        let n = name.lowercased()
        let svc = Set(serviceUUIDs.map { $0.lowercased() })

        if !svc.isDisjoint(with: hidServices) { return .peripheral }
        if !svc.isDisjoint(with: audioServices) { return .peripheral }
        if !svc.isDisjoint(with: bodyServices) { return .wearable }

        if contains(n, peripheralWords) { return .peripheral }
        if contains(n, applianceWords) { return .appliance }
        if contains(n, wearableWords) { return .wearable }

        if !svc.isDisjoint(with: applianceServices) { return .appliance }
        if let manufacturerData, let kind = classifyManufacturer(manufacturerData) {
            return kind
        }
        return .unknown
    }

    /// 用 BLE Manufacturer Data 的公司 ID / 子类型过滤已知的非随身广播（AirTag/Find My、AirPods、AirPlay、Windows PC、米家信标）。
    static func classifyManufacturer(_ data: Data) -> DeviceKind? {
        let bytes = Array(data)
        guard bytes.count >= 2 else { return nil }
        let companyID = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        switch companyID {
        case 0x004C: // Apple Continuity TLV
            var i = 2
            var matched: DeviceKind?
            while i + 1 < bytes.count {
                let type = bytes[i]
                let len = Int(bytes[i + 1])
                if type == 0x10 {
                    // Nearby Info（iPhone / Watch / Mac 等），不当作信标噪声过滤
                    return nil
                }
                if type == 0x07 {
                    matched = .peripheral // AirPods / Beats
                } else if type == 0x02 || type == 0x09 || type == 0x12 {
                    // iBeacon / AirPlay Target / Find My（AirTag 等离线信标）
                    matched = matched ?? .appliance
                }
                guard len >= 0 else { break }
                i += 2 + len
            }
            return matched
        case 0x0157: // Huami / Amazfit / 小米手环 4–7
            return .wearable
        case 0x0006: // Microsoft（Windows 电脑 / Swift Pair / Xbox）
            return .peripheral
        case 0x038F: // Xiaomi（无手机/手环名称的匿名米家广播）
            return .appliance
        default:
            return nil
        }
    }

    private static let classicPhoneMinorTypes = [
        "mobilephone", "smartphone", "cellular", "wearable", "watch"
    ]
    private static let classicPeripheralMinorTypes = [
        "mouse", "keyboard", "trackpad", "pointing", "gamepad", "joystick",
        "headphone", "earphone", "microphone", "speakerphone",
        "headset", "speaker", "earbud", "audio", "handsfree"
    ]

    /// 经典蓝牙分类。优先系统蓝牙大类（CoD）/ system_profiler minorType，再用名字兜底。
    static func classifyClassic(
        name: String,
        majorClass: UInt32? = nil,
        minorType: String? = nil
    ) -> DeviceKind {
        if let majorClass {
            switch majorClass {
            case 0x02, 0x07: // kBluetoothDeviceClassMajorPhone / Wearable
                return .wearable
            case 0x04, 0x05: // kBluetoothDeviceClassMajorAudio / Peripheral
                return .peripheral
            default:
                break
            }
        }
        if let minor = minorType?.lowercased(), !minor.isEmpty {
            if contains(minor, classicPeripheralMinorTypes) { return .peripheral }
            if minor == "phone" || contains(minor, classicPhoneMinorTypes) { return .wearable }
        }
        return classify(name: name, serviceUUIDs: [])
    }

    private static func contains(_ name: String, _ words: [String]) -> Bool {
        for w in words where name.contains(w) { return true }
        return false
    }
}
