// PresenceMonitor.swift — 蓝牙在场引擎
//
// 常驻扫描 BLE 广播，维护每个设备的实时 RSSI（EMA 平滑 + 60 秒历史），
// 并根据双阈值（解锁强度 / 锁屏强度）输出在场状态。
//
// 名称优先使用手工别名、可读的广播名和系统为该 BLE 外设提供的名称。
// 手动识别时，还可以从同一 BLE 外设读取名称，或用完整地址匹配一次经典蓝牙查询。
import Foundation
import CoreBluetooth
import IOBluetooth

/// 单个设备的实时读数
struct DeviceReading {
    let id: String                 // CBPeripheral.identifier.uuidString
    var name: String               // 广播里带来的名字（可能是随机串）
    var peripheralName: String?    // peripheral.name：bluetoothd 名字缓存，与系统蓝牙列表同源
    var connectable = false
    var classicAddresses: Set<String> = []
    var rawRSSI: Int               // 最近一次原始 RSSI
    var emaRSSI: Double            // 指数滑动平均
    var lastSeen: Date
    var history: [Int?]            // 最近 60 秒，每秒一个采样；nil = 该秒无信号
    /// 广播里出现过的服务号（小写），用来判断这是手机/手环还是鼠标键盘
    var serviceUUIDs: Set<String> = []
    /// 厂商自定义广播数据（用于识别 Find My / AirPods / Windows PC 等常见噪声）
    var manufacturerData: Data? = nil
}

/// 在场状态（四态，含死区）
enum PresenceState: String {
    case present  = "在场"
    case deadzone = "过渡"
    case absent   = "离开"
    case unknown  = "未知"

    var symbol: String {
        switch self {
        // 用 Geometric Shapes 区的实心圆，不用 emoji：
        // 任何 emoji 都会让 CoreText 把 180MB 的 Apple Color Emoji 字体私有化进本进程。
        case .present:  return "●"
        case .deadzone: return "●"
        case .absent:   return "●"
        case .unknown:  return "●"
        }
    }

    var asCombined: ClassicCombinedPresence {
        switch self {
        case .present:  return .present
        case .deadzone: return .deadzone
        case .absent:   return .absent
        case .unknown:  return .unknown
        }
    }

    init(_ combined: ClassicCombinedPresence) {
        switch combined {
        case .present:  self = .present
        case .deadzone: self = .deadzone
        case .absent:   self = .absent
        case .unknown:  self = .unknown
        }
    }
}

final class PresenceMonitor: NSObject {

    static let shared = PresenceMonitor()

    /// EMA 平滑系数
    private let alpha = 0.3
    /// 设备行显示「实时 dBm」和「N 秒前」的窗口。
    /// 手机/手环的 BLE 广播间隔常有 10–20 秒（iPhone 的 Continuity 广播尤其稀疏），
    /// 取太短会让界面上数字不停闪成「—」。
    private let freshWindow: TimeInterval = 20
    /// 判定在场 / 离开所用的「最近广播」窗口。只要窗口内有过广告，
    /// 就用平滑后的 RSSI 判强弱；窗口远宽于广播间隔，状态便不会在两包之间来回跳。
    private let presenceWindow: TimeInterval = 45
    /// 超过这个秒数完全没收到任何广播，判定为离开（关机 / 走远到扫不到）。
    let staleThreshold: TimeInterval = 60
    /// 未信任且没有可读名称的 BLE 广播：过远（隔壁/楼道）不收录，短暂静默后尽快清理
    private let unnamedMinRSSI = -80
    private let unnamedExpireAge: TimeInterval = 30

    /// 启动/新勾选设备后的「宽限期」：这段时间内没见过广播仍算「未知」，
    /// 给蓝牙扫描留出时间，避免一启动就判离开而触发锁屏。
    /// 超过宽限期仍没见过 → 判「离开」，否则 App 重启后只要设备一直不广播，
    /// 状态就会永远停在「未知」，自动锁屏彻底失效。
    private let unknownGracePeriod: TimeInterval = 30
    private var trustedSince: [String: Date] = [:]
    private let historyLength = 60

    private var central: CBCentralManager!
    private var devices: [String: DeviceReading] = [:]
    private var sampleTimer: Timer?
    private var tickCount = 0

    // 名字解析
    private var peripherals: [String: CBPeripheral] = [:]
    private var gattNames: [String: String] = [:]      // 读到过的不易失名字
    private var resolving: Set<String> = []
    private var gattParts: [String: [String: String]] = [:]
    private var gattReads: [String: Int] = [:]
    private var gattSvcPending: [String: Int] = [:]            // 正在连接读取
    private var nameFailed: Set<String> = []           // 读失败过的不再自动重试

    let classicLookup = ClassicNameLookup()
    private let classicProbe = ClassicProbe()
    private(set) var classicObservations: [String: ClassicObservation] = [:]
    private(set) var classicSignals: [String: ClassicSignal] = [:]
    private(set) var classicConnected: Set<String> = []
    private var nextClassicProbe: TimeInterval = 0
    private var classicSleeping = false
    private var lastDiscoverNotify: TimeInterval = 0
    /// 高频 BLE 回调路径缓存已知设备 ID 集合，避免每秒几十次陌生广播包反复查 UserDefaults
    private var cachedTrustedIDs: Set<String> = Set(Settings.shared.trustedDeviceIDs)
    private var cachedNamedIDs: Set<String> = Set(Settings.shared.deviceAliases.keys).union(Settings.shared.learnedNames.keys)
    private var searchTargets: Set<String>?
    private var attemptedNames: Set<String> = []
    private var activeSearchRead: String?
    private var nameReadTimeout: DispatchWorkItem?
    private(set) var nameSearchStatus: String?
    var identifyingNames: Bool { searchTargets != nil }

    private(set) var bluetoothState: CBManagerState = .unknown
    /// 所有带真实 RSSI 读数的信任设备（BLE + 已连接且有 rawRSSI 的经典蓝牙）的在场状态。
    /// 自动解锁、弹窗填密与手动锁屏保护都基于此状态，保证有真实距离强度把关。
    private(set) var signalPresence: PresenceState = .unknown {
        didSet { if oldValue != signalPresence { onSignalPresenceChange?(signalPresence) } }
    }
    var onSignalPresenceChange: ((PresenceState) -> Void)?
    private(set) var presence: PresenceState = .unknown

    /// 设备表或 RSSI 发生变化（主线程）
    var onUpdate: (() -> Void)?
    /// 在场状态发生跃变（主线程）
    var onPresenceChange: ((PresenceState) -> Void)?

    private override init() {
        super.init()
        classicLookup.onDevicesChanged = { [weak self] in
            self?.onUpdate?()
        }
        classicProbe.onResult = { [weak self] id, outcome in
            self?.handleClassicProbe(id: id, outcome: outcome)
        }
        central = CBCentralManager(
            delegate: self,
            queue: nil,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.sampleTick()
        }
        t.tolerance = 0.25
        RunLoop.main.add(t, forMode: .common)
        sampleTimer = t
    }

    // MARK: - 名字

    private static let opaqueNameCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/="
    )
    private static let opaqueNameMarkers = CharacterSet(charactersIn: "0123456789+/=")

    /// 识别类似 Base64 的匿名广播名，同时保留无空格的设备型号名。
    static func looksRandom(_ s: String) -> Bool {
        if s.isEmpty || s == "未知设备" { return true }
        guard s.utf8.count >= 20,
              s.unicodeScalars.allSatisfy(opaqueNameCharacters.contains),
              s.rangeOfCharacter(from: .uppercaseLetters) != nil,
              s.rangeOfCharacter(from: .lowercaseLetters) != nil,
              s.rangeOfCharacter(from: opaqueNameMarkers) != nil else { return false }
        return DeviceClassifier.classify(name: s, serviceUUIDs: []) == .unknown
    }

    /// 界面上应显示的名字。识别不出真名时带上 identifier 前缀，方便区分多个"未知设备"
    func displayName(_ id: String) -> String {
        // 优先级：本 App 里手动改的名 > 广播名 > 系统缓存名 > 记住的名 > GATT 读到的型号。
        // 广播名是用户在设备设置里起的（比如把 iPhone 改名成 xiaomi17），排最前；
        // 但安卓广播名常是随机串，这时要用 peripheral.name（系统蓝牙列表显示的那份
        // bluetoothd 缓存名）补位，不能让随机串把它盖成"未知设备"。
        if let a = Settings.shared.alias(id) { return a }
        if ClassicObservation.isClassic(id) {
            if let item = classicLookup.device(forID: id), !item.name.isEmpty, item.name != item.id {
                return item.name
            }
            if let l = Settings.shared.learnedName(id) { return l }
            if let devName = ClassicNameLookup.resolveDevice(address: ClassicObservation.address(id))?
                .name?.trimmingCharacters(in: .whitespacesAndNewlines),
               !devName.isEmpty {
                return devName
            }
            return "经典蓝牙 · " + String(ClassicObservation.address(id).suffix(5))
        }
        if let d = devices[id] {
            if Self.isHumanName(d.name) { return d.name }
            if let pn = d.peripheralName, Self.isHumanName(pn) { return pn }
        }
        if let l = Settings.shared.learnedName(id) { return l }
        if let g = gattNames[id] { return g }
        return "未知设备 · " + String(id.prefix(8))
    }

    /// 名字是否还是占位（用于界面配色与"命名"按钮）
    func isUnknownName(_ id: String) -> Bool {
        if ClassicObservation.isClassic(id) { return false }
        if Settings.shared.alias(id) != nil { return false }
        if let d = devices[id], Self.isHumanName(d.name) || (d.peripheralName.map(Self.isHumanName) ?? false) {
            return false
        }
        if Settings.shared.learnedName(id) != nil { return false }
        if gattNames[id] != nil { return false }
        return true
    }

    /// 是不是"人能认出的真名"（非空、非占位、不像随机串）
    private static func isHumanName(_ s: String) -> Bool {
        !s.isEmpty && s != "未知设备" && !looksRandom(s)
    }

    /// 记住一个真名（去重写入，避免每次广播都碰 UserDefaults）
    private func learn(_ id: String, _ name: String) {
        guard Self.isHumanName(name), Settings.shared.learnedName(id) != name else { return }
        Settings.shared.setLearnedName(id, name)
    }

    /// 名字是否还需要解析（用来在界面上显示"识别中…"）
    func isResolvingName(_ id: String) -> Bool { resolving.contains(id) }

    /// 名字是否是真正可读的名字（而不是占位）
    func hasRealName(_ id: String) -> Bool { !isUnknownName(id) }

    /// One finite pass, independent of the trust list and any presence thresholds.
    func identifyNames() {
        guard bluetoothState == .poweredOn, !identifyingNames else { return }
        classicProbe.cancelAll()
        searchTargets = Set(devices.keys.filter(isUnknownName))
        attemptedNames = []
        nameSearchStatus = "正在通过经典蓝牙查询设备名称…"
        classicLookup.start()
    }

    func stopIdentifyingNames(keepClassicNames: Bool = false) {
        guard identifyingNames else { return }
        searchTargets = nil
        classicLookup.reset(keepNames: keepClassicNames)
        if let id = activeSearchRead {
            endNameRead(id, cancelConnection: true)
        }
        activeSearchRead = nil
        nameSearchStatus = nil
    }

    private func updateNameSearch() {
        guard var targets = searchTargets else { return }
        if classicLookup.isSearching {
            targets.formUnion(devices.keys.filter(isUnknownName))
            searchTargets = targets
        }
        for id in targets where isUnknownName(id) {
            guard let device = devices[id] else { continue }
            if let name = peripherals[id]?.name, Self.isHumanName(name) {
                learn(id, name)
            } else if let name = ClassicNameLookup.name(for: device.classicAddresses, in: classicLookup.devices) {
                learn(id, name)
            }
        }
        guard !classicLookup.isSearching, resolving.isEmpty else { return }
        if let next = allDevices().first(where: {
            targets.contains($0.id) && !attemptedNames.contains($0.id) && $0.connectable
                && isFresh($0.id) && isUnknownName($0.id)
        }) {
            attemptedNames.insert(next.id)
            nameSearchStatus = "正在读取 BLE 设备名称…"
            requestRealName(next.id, forSetup: true)
            return
        }
        let count = targets.filter { !isUnknownName($0) }.count
        nameSearchStatus = "已补全 " + String(count) + " 个名称"
        if targets.isEmpty && classicLookup.devices.isEmpty {
            nameSearchStatus = "当前列表没有待补全的名称"
        } else if count == 0 && !classicLookup.devices.isEmpty {
            nameSearchStatus = "经典蓝牙发现 " + String(classicLookup.devices.count) + " 台设备，可直接勾选经典蓝牙条目"
        } else if count == 0 {
            nameSearchStatus = classicLookup.status ?? "本轮未取得可用于未知广播的名称"
        }
        searchTargets = nil
    }

    func requestRealName(_ id: String, forSetup: Bool = false) {
        guard bluetoothState == .poweredOn, gattNames[id] == nil, Settings.shared.alias(id) == nil,
              resolving.isEmpty, forSetup || !nameFailed.contains(id),
              let p = peripherals[id], p.state == .disconnected else { return }
        resolving.insert(id)
        if forSetup { activeSearchRead = id }
        p.delegate = self
        central.connect(p, options: nil)
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.resolving.contains(id) else { return }
            self.nameFailed.insert(id)
            self.endNameRead(id, cancelConnection: true)
        }
        nameReadTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: timeout)
        onUpdate?()
    }

    private func endNameRead(_ id: String, cancelConnection: Bool) {
        guard resolving.remove(id) != nil else { return }
        nameReadTimeout?.cancel()
        nameReadTimeout = nil
        gattReads[id] = nil
        gattSvcPending[id] = nil
        gattParts[id] = nil
        activeSearchRead = nil
        if cancelConnection, let peripheral = peripherals[id] { central.cancelPeripheralConnection(peripheral) }
        onUpdate?()
    }

    // MARK: - 对外查询

    /// 所有扫到过的设备，按"最近出现 + 信号强弱"排序
    func allDevices() -> [DeviceReading] {
        devices.values.sorted { a, b in
            let af = Date().timeIntervalSince(a.lastSeen) < freshWindow
            let bf = Date().timeIntervalSince(b.lastSeen) < freshWindow
            if af != bf { return af }
            return a.emaRSSI > b.emaRSSI
        }
    }

    func device(_ id: String) -> DeviceReading? { devices[id] }

    /// 设备当前是否新鲜（freshWindow 内有过 BLE 广播或经典蓝牙信号读数）
    func isFresh(_ id: String) -> Bool {
        if ClassicObservation.isClassic(id) {
            guard let s = classicSignals[id] else { return false }
            return Date().timeIntervalSince(s.lastSeen) < freshWindow
        }
        guard let d = devices[id] else { return false }
        return Date().timeIntervalSince(d.lastSeen) < freshWindow
    }

    /// 设备类别：决定它该不该出现在「设备」列表里（鼠标键盘不能代表"人在场"）
    func kind(_ id: String) -> DeviceKind {
        if ClassicObservation.isClassic(id) {
            if let item = classicLookup.device(forID: id) {
                let classified = DeviceClassifier.classifyClassic(
                    name: displayName(id),
                    majorClass: item.majorClass,
                    minorType: item.minorType
                )
                if classified != .unknown { return classified }
                if item.isPhone { return .wearable }
                return .unknown
            }
            return DeviceClassifier.classifyClassic(name: displayName(id))
        }
        guard let d = devices[id] else { return .unknown }
        return DeviceClassifier.classify(
            name: displayName(id),
            serviceUUIDs: d.serviceUUIDs,
            manufacturerData: d.manufacturerData
        )
    }

    /// 某设备当前可用的平滑 RSSI；不新鲜则返回 nil（兼容 BLE 与经典蓝牙）
    func liveRSSI(_ id: String) -> Int? {
        if ClassicObservation.isClassic(id) {
            guard let s = classicSignals[id], isFresh(id) else { return nil }
            return Int(s.emaRSSI.rounded())
        }
        guard let d = devices[id], isFresh(id) else { return nil }
        return Int(d.emaRSSI.rounded())
    }

    /// 界面显示的信号值：新鲜时用原始值，未超过 staleThreshold 时用平滑值
    func displayRSSI(_ id: String) -> Int? {
        if ClassicObservation.isClassic(id) {
            guard let s = classicSignals[id] else { return nil }
            let age = Date().timeIntervalSince(s.lastSeen)
            if age < freshWindow { return s.rawRSSI }
            return age < staleThreshold ? Int(s.emaRSSI.rounded()) : nil
        }
        guard let d = devices[id] else { return nil }
        let age = Date().timeIntervalSince(d.lastSeen)
        if age < freshWindow { return d.rawRSSI }
        return age < staleThreshold ? Int(d.emaRSSI.rounded()) : nil
    }

    /// 上次收到有效 RSSI 读数的时间（兼容 BLE 与经典蓝牙）
    func lastSignalDate(_ id: String) -> Date? {
        if ClassicObservation.isClassic(id) { return classicSignals[id]?.lastSeen }
        return devices[id]?.lastSeen
    }

    /// 最近 60 秒信号历史（兼容 BLE 与经典蓝牙）
    func history(for id: String) -> [Int?] {
        if ClassicObservation.isClassic(id) {
            return classicSignals[id]?.history ?? Array(repeating: nil, count: historyLength)
        }
        return devices[id]?.history ?? Array(repeating: nil, count: historyLength)
    }

    /// 这台设备是否可作为「解锁主设备」（所有 BLE 设备 + 已配对/有信号读数的经典蓝牙设备）
    func canUseAsPrimary(_ id: String) -> Bool {
        if !ClassicObservation.isClassic(id) { return true }
        if classicSignals[id] != nil { return true }
        if classicLookup.device(forID: id)?.paired == true { return true }
        return ClassicNameLookup.resolveDevice(address: ClassicObservation.address(id))?.isPaired() == true
    }

    func isClassicConnected(_ id: String) -> Bool {
        classicConnected.contains(id)
    }

    /// 信任设备中最强的实时 RSSI（用于菜单栏显示）
    func bestTrustedRSSI() -> Int? {
        let trusted = Settings.shared.trustedDeviceIDs
        var best: Int? = nil
        for id in trusted {
            if let v = liveRSSI(id) { best = max(best ?? v, v) }
        }
        return best
    }

    var isConfigured: Bool { !Settings.shared.trustedDeviceIDs.isEmpty }

    /// Only user-selected classic addresses are monitored.
    func syncClassicTargets() {
        let targets = Set(Settings.shared.trustedDeviceIDs.filter(ClassicObservation.isClassic))
        guard Set(classicObservations.keys) != targets else { return }
        classicProbe.cancelAll()
        classicObservations = classicObservations.filter { targets.contains($0.key) }
        for id in targets where classicObservations[id] == nil {
            classicObservations[id] = ClassicObservation()
        }
        nextClassicProbe = 0
    }

    func setClassicSleeping(_ sleeping: Bool) {
        classicSleeping = sleeping
        clearClassicEvidence()
    }

    private func clearClassicEvidence() {
        classicProbe.cancelAll()
        classicObservations.removeAll()
        classicSignals.removeAll()
        classicConnected.removeAll()
        nextClassicProbe = 0
    }

    private func recordClassicRSSI(_ id: String, rssi: Int, at now: Date) {
        if var existing = classicSignals[id] {
            existing.update(rssi: rssi, at: now, alpha: alpha, resetAfter: freshWindow)
            classicSignals[id] = existing
        } else {
            classicSignals[id] = ClassicSignal(rssi: rssi, at: now, historyLength: historyLength)
            Log.debug("经典蓝牙读到信号 \(displayName(id)) rssi=\(rssi)")
        }
    }

    private func receiveClassic(_ id: String, rssi: Int?) {
        guard bluetoothState == .poweredOn, !classicSleeping, classicObservations[id] != nil else { return }
        classicObservations[id]?.receive(at: ClassicObservation.now)
        if let rssi, let valid = ClassicSignal.validRSSI(rssi) {
            recordClassicRSSI(id, rssi: valid, at: Date())
        }
    }

    private func handleClassicProbe(id: String, outcome: ClassicProbe.Outcome) {
        guard bluetoothState == .poweredOn, !classicSleeping, classicObservations[id] != nil else { return }
        switch outcome {
        case .connected(let rssi):
            classicConnected.insert(id)
            receiveClassic(id, rssi: rssi)
        case .reachable:
            receiveClassic(id, rssi: nil)
        case .missed:
            classicConnected.remove(id)
            classicObservations[id]?.completeWithoutResponse(at: ClassicObservation.now)
        case .interrupted:
            classicObservations[id]?.interrupt()
        }
        recomputePresence()
        onUpdate?()
    }

    private func sampleClassic() {
        guard !classicSleeping, bluetoothState == .poweredOn else { return }
        syncClassicTargets()
        if tickCount % 15 == 0 {
            classicLookup.refreshPairedDevices(includeSystemProfiler: false)
        }

        let nowDate = Date()
        var stillConnected = Set<String>()
        var disconnected = Set<String>()

        // 单次获取系统已配对设备映射表，避免在循环里每秒多次同步调用 IOBluetoothDevice.pairedDevices() IPC
        var pairedByAddr: [String: IOBluetoothDevice] = [:]
        if let rawPaired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] {
            for dev in rawPaired {
                guard let rawAddr = dev.addressString else { continue }
                pairedByAddr[ClassicObservation.normalizeAddress(rawAddr)] = dev
            }
        }

        // 对系统里本就处于已连接状态的配对设备，只被动读取 rawRSSI（不向未勾选设备发起连接）
        for item in classicLookup.devices where item.paired {
            let id = ClassicObservation.deviceID(item.id)
            guard classicObservations[id] == nil else { continue }
            if let device = pairedByAddr[item.id], device.isConnected() {
                stillConnected.insert(id)
                if let rssi = ClassicProbe.liveRawRSSI(device) {
                    recordClassicRSSI(id, rssi: rssi, at: nowDate)
                }
            }
        }

        for id in Array(classicObservations.keys) {
            let addr = ClassicObservation.normalizeAddress(ClassicObservation.address(id))
            let device = pairedByAddr[addr] ?? IOBluetoothDevice(addressString: addr)
            if let device, device.isConnected() {
                stillConnected.insert(id)
                receiveClassic(id, rssi: ClassicProbe.liveRawRSSI(device))
            } else {
                disconnected.insert(id)
            }
        }
        classicConnected = stillConnected

        guard !disconnected.isEmpty, !classicLookup.isSearching, !classicProbe.isBusy else { return }
        let now = ClassicObservation.now
        let interval = ClassicProbePolicy.interval(screenLocked: SessionMonitor.screenIsLocked)
        if nextClassicProbe > now + interval {
            nextClassicProbe = now + interval
        }
        if now >= nextClassicProbe {
            nextClassicProbe = now + interval
            classicProbe.probe(ids: disconnected)
        }
    }

    // MARK: - 采样与判定

    private func sampleTick() {
        let now = Date()
        let trustedNow = Set(Settings.shared.trustedDeviceIDs)
        cachedTrustedIDs = trustedNow
        cachedNamedIDs = Set(Settings.shared.deviceAliases.keys).union(Settings.shared.learnedNames.keys)
        for (id, var d) in devices {
            let age = now.timeIntervalSince(d.lastSeen)
            // 长时间没广播、又不是信任设备 → 直接从列表里移除；
            // 未命名广播过期时间更短（30 秒），避免路过/随机轮换的匿名设备越攒越多。
            let expireAge: TimeInterval = isUnknownName(id) ? unnamedExpireAge : 150
            if age > expireAge, !trustedNow.contains(id) {
                devices.removeValue(forKey: id)
                peripherals.removeValue(forKey: id)
                continue
            }
            let fresh = age < freshWindow
            d.history.append(fresh ? Int(d.emaRSSI.rounded()) : nil)
            if d.history.count > historyLength {
                d.history.removeFirst(d.history.count - historyLength)
            }
            devices[id] = d
        }
        updateNameSearch()
        sampleClassic()
        for (id, var s) in classicSignals {
            let age = now.timeIntervalSince(s.lastSeen)
            if age > 150, !trustedNow.contains(id), classicObservations[id] == nil {
                classicSignals.removeValue(forKey: id)
                continue
            }
            s.appendHistory(at: now, freshWindow: freshWindow, limit: historyLength)
            classicSignals[id] = s
        }
        recomputePresence()

        // 锁屏时每 15 秒打一次心跳，方便排查锁屏后蓝牙是否还在采样；
        // 平时 5 分钟一次，避免日志被刷爆
        let locked = SessionMonitor.screenIsLocked
        if tickCount % (locked ? 15 : 300) == 0 {
            let sid = Settings.shared.primaryDeviceID ?? Settings.shared.trustedDeviceIDs.first
            if let sid, ClassicObservation.isClassic(sid) {
                if let s = classicSignals[sid] {
                    let age = now.timeIntervalSince(s.lastSeen)
                    let conn = classicConnected.contains(sid) ? "已连接" : "未连接"
                    Log.debug(String(format: "心跳 %@ %.0f dBm（%@，%@秒前）",
                                      displayName(sid), s.emaRSSI, conn, age < 1 ? "0" : String(Int(age))))
                } else {
                    let st = classicObservations[sid]?.state(at: ClassicObservation.now).rawValue ?? "未知"
                    Log.debug("心跳 经典蓝牙 \(displayName(sid)) 状态=\(st)")
                }
            } else if let sid, let d = devices[sid] {
                let age = now.timeIntervalSince(d.lastSeen)
                Log.debug(String(format: "心跳 %@ %.0f dBm，%@秒前收到广播",
                                  String(sid.prefix(8)), d.emaRSSI, age < 1 ? "0" : String(Int(age))))
            } else {
                Log.debug("心跳：主设备没有任何广播数据")
            }
        }
        tickCount += 1

        onUpdate?()
    }

    private func recomputePresence() {
        let trusted = Settings.shared.trustedDeviceIDs
        guard bluetoothState == .poweredOn else {
            signalPresence = .unknown
            setPresence(.unknown)
            return
        }
        let now = Date()
        var signalTargets: [String] = []
        var reachabilityStates: [ClassicObservation.State] = []
        for id in trusted {
            if !ClassicObservation.isClassic(id) {
                signalTargets.append(id)
                continue
            }
            if let sig = classicSignals[id] {
                let age = now.timeIntervalSince(sig.lastSeen)
                // 有新鲜 RSSI，或曾经有 RSSI 且目前已断连 → 按信号阈值与超时判定，绝不用“已连接”覆盖弱信号
                if age < presenceWindow || !classicConnected.contains(id) {
                    signalTargets.append(id)
                    continue
                }
            }
            reachabilityStates.append(classicObservations[id]?.state(at: ClassicObservation.now) ?? .pending)
        }

        signalPresence = computeSignalPresence(signalTargets)
        let combined = ClassicCombinedPresence.combine(
            hasSignalTargets: !signalTargets.isEmpty,
            signalState: signalPresence.asCombined,
            reachabilityStates: reachabilityStates
        )
        setPresence(PresenceState(combined))
    }

    private func computeSignalPresence(_ trusted: [String]) -> PresenceState {
        guard !trusted.isEmpty else {
            trustedSince.removeAll()
            return .unknown
        }
        let s = Settings.shared
        let now = Date()
        let trustedSet = Set(trusted)
        trustedSince = trustedSince.filter { trustedSet.contains($0.key) }
        for id in trusted where trustedSince[id] == nil {
            trustedSince[id] = now
        }
        var bestEMA: Double? = nil
        var mostRecentAge: TimeInterval = .infinity

        for id in trusted {
            let reading: (ema: Double, lastSeen: Date)?
            if ClassicObservation.isClassic(id) {
                reading = classicSignals[id].map { ($0.emaRSSI, $0.lastSeen) }
            } else {
                reading = devices[id].map { ($0.emaRSSI, $0.lastSeen) }
            }
            guard let reading else { continue }
            let age = now.timeIntervalSince(reading.lastSeen)
            mostRecentAge = min(mostRecentAge, age)
            if age < presenceWindow {
                bestEMA = max(bestEMA ?? -999, reading.ema)
            }
        }

        if let ema = bestEMA {
            let enter = Double(s.unlockThreshold)
            let exit = Double(s.lockThreshold)
            // 迟滞带：已经处在某一侧时允许 5dBm 的回退余量。
            // 否则信号在阈值附近 ±3dBm 的自然波动会让状态每秒来回跳，
            // 进而让「自动锁屏」「授权弹窗填写」随机触发。
            let h = Double(Settings.minHysteresis)

            let next: PresenceState
            if ema >= enter {
                next = .present
            } else if ema <= exit {
                next = .absent
            } else if signalPresence == .present && ema >= enter - h {
                next = .present          // 仍在迟滞带内，保持「在场」
            } else if signalPresence == .absent && ema <= exit + h {
                next = .absent           // 仍在迟滞带内，保持「离开」
            } else {
                next = .deadzone
            }
            return next
        }

        // 没有任何新鲜读数
        // 从没见过任何信任设备的广播（刚启动 / 刚勾选）→ 未知，而不是「离开」，
        // 否则每次启动都会立刻触发一次自动锁屏倒计时。
        let waitingForNewDevice = trusted.contains { id in
            guard let selectedAt = trustedSince[id],
                  now.timeIntervalSince(selectedAt) < unknownGracePeriod else { return false }
            let lastSeen = lastSignalDate(id) ?? .distantPast
            return lastSeen < selectedAt
        }
        if waitingForNewDevice {
            return .unknown
        }
        if mostRecentAge == .infinity {
            return .absent
        }
        if mostRecentAge >= staleThreshold {
            return .absent
        }
        return signalPresence
    }

    private func setPresence(_ p: PresenceState) {
        guard p != presence else { return }
        let old = presence
        presence = p
        Log.info("在场状态: \(old.rawValue) → \(p.rawValue)\(bestTrustedRSSI().map { " @\($0)dBm" } ?? "")")
        onPresenceChange?(p)
    }

    // MARK: - 手动重扫

    /// 清空设备表并重启扫描（设置界面上的「重新扫描」）
    func rescan() {
        stopIdentifyingNames()
        if let id = resolving.first { endNameRead(id, cancelConnection: true) }
        devices.removeAll()
        peripherals.removeAll()
        onUpdate?()
        guard bluetoothState == .poweredOn else { return }
        classicLookup.refreshPairedDevices(includeSystemProfiler: true)
        central.stopScan()
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        Log.info("已清空设备表并重新开始扫描")
    }
}

// MARK: - CBCentralManagerDelegate

extension PresenceMonitor: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothState = central.state
        if central.state != .poweredOn {
            clearClassicEvidence()
            signalPresence = .unknown
            setPresence(.unknown)
            stopIdentifyingNames()
            classicLookup.reset()
            if let id = resolving.first { endNameRead(id, cancelConnection: false) }
        }
        switch central.state {
        case .poweredOn:
            Log.info("蓝牙已就绪，开始扫描")
            classicLookup.refreshPairedDevices(includeSystemProfiler: true)
            central.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
        case .poweredOff:
            Log.warn("蓝牙已关闭")
            setPresence(.unknown)
        case .unauthorized:
            Log.error("蓝牙未授权")
            setPresence(.unknown)
        case .unsupported:
            Log.error("本机不支持蓝牙")
            setPresence(.unknown)
        default:
            Log.info("蓝牙状态: \(central.state.rawValue)")
        }
        onUpdate?()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let id = peripheral.identifier.uuidString
        let rssi = RSSI.intValue
        // 127 是 CoreBluetooth 表示"不可用"的哨兵值
        guard rssi != 127, rssi < 0 else { return }

        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let periphName = peripheral.name
        let mfgData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let name = (advName?.isEmpty == false ? advName! : (periphName ?? "未知设备"))

        // 未勾选、无可读名称、且信号很弱的匿名广播（多为邻居设备或路过信标）直接纯内存快速丢弃
        let isTrustedCached = cachedTrustedIDs.contains(id)
        if devices[id] == nil && !isTrustedCached && !cachedNamedIDs.contains(id) {
            let hasReadableName = Self.isHumanName(name) || (periphName.map(Self.isHumanName) ?? false)
            if !hasReadableName && rssi < unnamedMinRSSI {
                return
            }
        }

        // 广播包和 scan response 是分开来的：有的包带服务号、有的不带。
        // 所以对同一台设备按并集累积，不要用后到的空包覆盖掉已知信息。
        let uuids = Set(((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? [])
            .map { $0.uuidString.lowercased() })

        peripherals[id] = peripheral

        let now = Date()
        if var existing = devices[id] {
            existing.rawRSSI = rssi
            existing.emaRSSI = alpha * Double(rssi) + (1 - alpha) * existing.emaRSSI
            existing.lastSeen = now
            existing.serviceUUIDs.formUnion(uuids)
            if let mfgData { existing.manufacturerData = mfgData }
            // 设备改名后广播名会变，只要新名字不是随机串就跟着更新
            if name != "未知设备", !Self.looksRandom(name) {
                existing.name = name
            }
            // 系统缓存名（peripheral.name）单独保存：广播名是随机串时它是唯一真名
            if let pn = periphName, Self.isHumanName(pn) {
                existing.peripheralName = pn
            }
            // 任一来源的真名都记住，重启后不依赖再次收到广播
            learn(id, name)
            if let pn = periphName { learn(id, pn) }
            devices[id] = existing
        } else {
            devices[id] = DeviceReading(
                id: id,
                name: name,
                peripheralName: (periphName.map(Self.isHumanName) ?? false) ? periphName : nil,
                rawRSSI: rssi,
                emaRSSI: Double(rssi),
                lastSeen: now,
                history: Array(repeating: nil, count: historyLength),
                serviceUUIDs: uuids,
                manufacturerData: mfgData
            )
            learn(id, name)
            if let pn = periphName { learn(id, pn) }
            Log.debug("发现新设备 \(name) (\(id.prefix(8))) rssi=\(rssi)")
        }

        if let flag = advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber {
            devices[id]?.connectable = flag.boolValue
        }
        if let mfgData,
           let address = BluetoothNameIdentity.swiftPairAddress(mfgData) {
            devices[id]?.classicAddresses.insert(address)
        }

        // 仅信任设备的广播会影响在场状态，避免周围几十台无关 BLE 广播每秒触发上百次主线程刷新
        if isTrustedCached || Settings.shared.isTrusted(id) {
            cachedTrustedIDs.insert(id)
            recomputePresence()
            let nowMono = ProcessInfo.processInfo.systemUptime
            if nowMono - lastDiscoverNotify >= 0.35 {
                lastDiscoverNotify = nowMono
                onUpdate?()
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard resolving.contains(peripheral.identifier.uuidString) else { return }
        peripheral.discoverServices(nameServices(for: peripheral.identifier.uuidString))
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        let id = peripheral.identifier.uuidString
        nameFailed.insert(id)
        endNameRead(id, cancelConnection: false)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        let id = peripheral.identifier.uuidString
        endNameRead(id, cancelConnection: false)
    }
}

// MARK: - CBPeripheralDelegate（读 GAP Device Name / Device Information）

extension PresenceMonitor: CBPeripheralDelegate {

    private static let basicNameServices = ["1800", "180A"].map { CBUUID(string: $0) }

    private func nameServices(for id: String) -> [CBUUID] {
        if activeSearchRead == id { return Self.basicNameServices }
        return Self.basicNameServices + [CBUUID(string: "180F")]
    }

    private func nameCharacteristics(for service: CBService, deviceID: String) -> [CBUUID] {
        let ids: [String]
        if activeSearchRead == deviceID {
            ids = service.uuid == CBUUID(string: "1800") ? ["2A00"] : ["2A23"]
        } else {
            ids = ["2A00", "2A24", "2A25", "2A29"]
        }
        return ids.map { CBUUID(string: $0) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let id = peripheral.identifier.uuidString
        guard resolving.contains(id) else { return }
        let wantedServices = nameServices(for: id)
        let targets = (peripheral.services ?? []).filter { wantedServices.contains($0.uuid) }
        guard !targets.isEmpty else {
            finishName(id, peripheral: peripheral)
            return
        }
        gattSvcPending[id] = targets.count
        for service in targets {
            peripheral.discoverCharacteristics(nameCharacteristics(for: service, deviceID: id), for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        let id = peripheral.identifier.uuidString
        guard resolving.contains(id) else { return }
        let wanted = nameCharacteristics(for: service, deviceID: id)
        for ch in service.characteristics ?? [] {
            guard wanted.contains(ch.uuid), ch.properties.contains(.read) else { continue }
            gattReads[id, default: 0] += 1
            peripheral.readValue(for: ch)
        }
        let left = max(0, (gattSvcPending[id] ?? 1) - 1)
        gattSvcPending[id] = left
        if left == 0 && (gattReads[id] ?? 0) == 0 {
            finishName(id, peripheral: peripheral)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let id = peripheral.identifier.uuidString
        guard resolving.contains(id) else { return }
        let u = characteristic.uuid.uuidString.uppercased()
        if error == nil, u == "2A23", characteristic.service?.uuid == CBUUID(string: "180A"),
           let data = characteristic.value, let address = BluetoothNameIdentity.systemIDAddress(data) {
            devices[id]?.classicAddresses.insert(address)
        } else if error == nil, u != "2A23", let d = characteristic.value,
           let txt = String(data: d, encoding: .utf8)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !txt.isEmpty {
            gattParts[id, default: [:]][u] = txt
        }
        let left = max(0, (gattReads[id] ?? 1) - 1)
        gattReads[id] = left
        if left == 0, gattSvcPending[id] == 0 { finishName(id, peripheral: peripheral) }
    }

    private func finishName(_ id: String, peripheral: CBPeripheral) {
        let parts = gattParts[id] ?? [:]
        let setup = activeSearchRead == id
        var chosen: String?
        if setup, let device = devices[id] {
            chosen = ClassicNameLookup.name(for: device.classicAddresses, in: classicLookup.devices)
        }
        if chosen == nil, let n = parts["2A00"], Self.isHumanName(n) { chosen = n }
        if chosen == nil, let n = peripheral.name, Self.isHumanName(n) { chosen = n }
        if chosen == nil && !setup {
            let model = [parts["2A24"], parts["2A29"]].compactMap { $0 }.joined(separator: " · ")
            if !model.isEmpty { chosen = model }
            else if let sn = parts["2A25"] { chosen = "SN " + sn }
        }
        if let name = chosen {
            gattNames[id] = name
            if setup { learn(id, name) }
            Log.info("识别设备: \(name) (\(id.prefix(8)))")
        } else {
            nameFailed.insert(id)
            Log.debug("设备未暴露名称特征: \(id.prefix(8))")
        }
        endNameRead(id, cancelConnection: true)
    }
}
