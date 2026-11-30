// AppModel.swift — SwiftUI 的数据桥
//
// 引擎是纯 AppKit/Foundation 的老代码，这里每秒取一次快照喂给 SwiftUI，
// 不侵入原有逻辑。

import SwiftUI
import AppKit
import Combine
import CoreBluetooth

struct DeviceVM: Identifiable, Equatable {
    let id: String
    var name: String
    var rssi: Int?
    var age: TimeInterval
    var hasRecentBroadcast: Bool
    var trusted: Bool
    var primary: Bool
    var unknownName: Bool
    var resolving: Bool
    var kind: DeviceKind = .unknown
    var classicState: ClassicObservation.State?
    var isClassic: Bool { ClassicObservation.isClassic(id) }

    var broadcastAgeText: String {
        let seconds = max(0, Int(age))
        return seconds == 0 ? "刚收到广播" : "\(seconds) 秒前"
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // 顶部
    @Published var presenceText: String = "未知"
    @Published var presenceState: PresenceState = .unknown
    @Published var presenceDot: Color = .gray
    @Published var bestRSSI: Int? = nil
    @Published var paused = false
    @Published var showInMenuBar = Settings.shared.showInMenuBar

    // 信号
    @Published var history: [Int?] = Array(repeating: nil, count: 60)

    // 设备
    @Published var devices: [DeviceVM] = []
    @Published var trustedCount = 0
    @Published var hiddenDeviceCount = 0
    @Published var wearableOnly = Settings.shared.wearableOnly
    /// 主设备不是手机/手环（例如被设成了键盘），自动锁屏会失效
    @Published var primaryIsWeak = false
    /// 主设备名：不看它此刻在不在广播里，只要设过就有名字
    /// 同名多 MAC（耳机、手环常见）合成一行：优先留已勾选/主设备那条，否则留信号最强的。
    /// 勾选和星标仍作用于代表行的 id，所以状态不会因为合并而丢。
    var displayDevices: [DeviceVM] {
        var best: [String: DeviceVM] = [:]
        var order: [String] = []
        func rank(_ d: DeviceVM) -> Int {
            (d.primary ? 2 : 0) + (d.trusted ? 1 : 0)
        }
        for d in devices {
            let key = d.isClassic ? d.id : "ble:" + d.name
            if let old = best[key] {
                let better = rank(d) > rank(old)
                    || (rank(d) == rank(old) && (d.rssi ?? -999) > (old.rssi ?? -999))
                if better { best[key] = d }
            } else {
                best[key] = d
                order.append(key)
            }
        }
        return order.compactMap { best[$0] }
    }

    var primaryName: String {
        guard let id = Settings.shared.primaryDeviceID else { return "" }
        return PresenceMonitor.shared.displayName(id)
    }

    // 阈值
    @Published var unlockThreshold = Settings.shared.unlockThreshold
    @Published var lockThreshold = Settings.shared.lockThreshold

    // 行为
    @Published var autoFill = Settings.shared.authFillEnabled
    @Published var autoUnlock = Settings.shared.autoUnlockEnabled
    @Published var autoLock = Settings.shared.autoLockEnabled
    @Published var cooldown: Double = Settings.shared.authCooldown
    @Published var delay: Double = Settings.shared.autoLockDelay

    // 权限 / 状态
    @Published var axTrusted = false
    @Published var hasPassword = false
    @Published private(set) var bluetoothState: CBManagerState = .unknown
    @Published var launchAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
    @Published var loginItemProblem: String? = nil

    var bluetoothOn: Bool { bluetoothState == .poweredOn }

    var bluetoothStatusText: String? {
        switch bluetoothState {
        case .poweredOn:    return nil
        case .poweredOff:   return "蓝牙已关闭"
        case .unauthorized: return "NearbyPass 未获蓝牙权限"
        case .unsupported:  return "此 Mac 不支持蓝牙扫描"
        default:            return "正在等待蓝牙就绪"
        }
    }

    private var timer: Timer?

    private init() {}

    func start() {
        refresh()
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let s = Settings.shared
        let p = PresenceMonitor.shared

        presenceText = p.presence.rawValue
        presenceState = p.presence
        presenceDot = Self.dot(for: p.presence)
        bestRSSI = p.bestTrustedRSSI()
        paused = s.paused
        showInMenuBar = s.showInMenuBar
        if bluetoothState != p.bluetoothState { bluetoothState = p.bluetoothState }
        // 登录项状态以系统为准：用户可能直接在「系统设置 › 登录项」里改
        let loggedIn = LoginItem.isEnabled || LoginItem.needsApproval
        if loggedIn != launchAtLogin { launchAtLogin = loggedIn }

        // 曲线：取主设备（没有就取最强信任设备）
        let mainID = s.primaryDeviceID ?? s.trustedDeviceIDs.first
        if let id = mainID, let d = p.device(id) {
            history = d.history
        } else {
            history = Array(repeating: nil, count: 60)
        }

        let ble: [DeviceVM] = p.allDevices().map { d in
            let age = Date().timeIntervalSince(d.lastSeen)
            let live = p.isFresh(d.id) ? d.rawRSSI : nil
            let shown: Int? = live ?? (age < p.staleThreshold ? Int(d.emaRSSI.rounded()) : nil)
            return DeviceVM(
                id: d.id,
                name: p.displayName(d.id),
                rssi: shown,
                age: age,
                hasRecentBroadcast: live != nil,
                trusted: s.isTrusted(d.id),
                primary: s.primaryDeviceID == d.id,
                unknownName: p.isUnknownName(d.id),
                resolving: p.isResolvingName(d.id),
                kind: p.kind(d.id)
            )
        }

        var classics = p.classicLookup.devices
        for id in s.trustedDeviceIDs where ClassicObservation.isClassic(id) {
            let address = ClassicObservation.address(id)
            if !classics.contains(where: { $0.id == address }) {
                classics.append(.init(id: address, name: s.learnedName(id) ?? "经典蓝牙设备"))
            }
        }
        let classicRows = classics.map { device in
            let id = ClassicObservation.deviceID(device.id)
            let observation = p.classicObservations[id]
            return DeviceVM(id: id, name: s.alias(id) ?? device.name, rssi: nil,
                            age: observation?.lastSeen.map { BroadcastTest.now - $0 } ?? 0,
                            hasRecentBroadcast: false, trusted: s.isTrusted(id), primary: false,
                            unknownName: false, resolving: false,
                            kind: device.isPhone ? .wearable : DeviceClassifier.classify(name: device.name, serviceUUIDs: []),
                            classicState: observation?.state(at: BroadcastTest.now))
        }
        let all = classicRows + ble

        // 只留随身设备；已勾选的和当前主设备无论何时都保留，
        // 否则一旦被过滤掉，用户就没有入口取消勾选了。
        let filterOn = s.wearableOnly
        let visible = filterOn
            ? all.filter { $0.kind.isPresenceCapable || $0.trusted || $0.primary }
            : all
        // 随身设备排在前面，其余保持原有相对顺序（不按 RSSI 排，避免行每秒跳动）
        devices = visible.filter { $0.kind.isPresenceCapable }
                + visible.filter { !$0.kind.isPresenceCapable }
        hiddenDeviceCount = all.count - visible.count
        wearableOnly = filterOn

        if let pid = s.primaryDeviceID, p.device(pid) != nil {
            primaryIsWeak = !p.kind(pid).isPresenceCapable
        } else {
            primaryIsWeak = false
        }
        trustedCount = s.trustedDeviceIDs.count

        unlockThreshold = s.unlockThreshold
        lockThreshold = s.lockThreshold
        autoFill = s.authFillEnabled
        autoUnlock = s.autoUnlockEnabled
        autoLock = s.autoLockEnabled
        cooldown = s.authCooldown
        delay = s.autoLockDelay

        axTrusted = AX.isTrusted
        hasPassword = KeychainStore.shared.hasPassword()
    }

    private static func dot(for p: PresenceState) -> Color {
        switch p {
        case .present:  return Color(white: 0.92)
        case .deadzone: return Color(white: 0.62)
        case .absent:   return Color(white: 0.42)
        case .unknown:  return .gray
        }
    }

    // MARK: - 动作

    func toggleTrust(_ id: String) {
        let s = Settings.shared
        let next = !s.isTrusted(id)
        s.setTrusted(id, next)
        if ClassicObservation.isClassic(id) {
            if next, let device = PresenceMonitor.shared.classicLookup.devices.first(where: {
                $0.id == ClassicObservation.address(id)
            }) { s.setLearnedName(id, device.name) }
            PresenceMonitor.shared.syncClassicTargets()
        } else if next {
            if s.primaryDeviceID == nil { s.primaryDeviceID = id }
            PresenceMonitor.shared.requestRealName(id)
        }
        refresh()
    }

    func setPrimary(_ id: String) {
        guard !ClassicObservation.isClassic(id) else { return }
        Settings.shared.primaryDeviceID = id
        if !Settings.shared.isTrusted(id) { Settings.shared.setTrusted(id, true) }
        refresh()
    }

    func setWearableOnly(_ on: Bool) {
        Settings.shared.wearableOnly = on
        refresh()
    }

    /// 已注册但用户还没在系统设置里放行
    var loginItemNeedsApproval: Bool { LoginItem.needsApproval }

    func setLaunchAtLogin(_ on: Bool) {
        if let err = LoginItem.set(on) {
            loginItemProblem = err
            Log.error("登录项设置失败：\(err)")
        } else {
            loginItemProblem = nil
            Log.info("登录项已\(on ? "启用" : "关闭")（\(LoginItem.statusText)）")
        }
        launchAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
    }

    func rename(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Settings.shared.setAlias(id, trimmed.isEmpty ? nil : trimmed)
        refresh()
    }

    func setThresholds(low: Int, high: Int) {
        let s = Settings.shared
        s.lockThreshold = low
        s.unlockThreshold = high
        refresh()
    }

    func setAutoFill(_ v: Bool) { Settings.shared.authFillEnabled = v; refresh() }
    func setAutoUnlock(_ v: Bool) { Settings.shared.autoUnlockEnabled = v; refresh() }
    func setAutoLock(_ v: Bool) { Settings.shared.autoLockEnabled = v; refresh() }
    func setCooldown(_ v: Double) { Settings.shared.authCooldown = v; refresh() }
    func setDelay(_ v: Double) { Settings.shared.autoLockDelay = v; refresh() }
    func setPaused(_ v: Bool) { Settings.shared.paused = v; refresh() }

    func setShowInMenuBar(_ v: Bool) {
        showInMenuBar = v            // 先落地到 UI 状态，避免 toggle 回弹
        Settings.shared.showInMenuBar = v
        (NSApp.delegate as? AppDelegate)?.applyMenuBarVisibility()
        refresh()
    }
    func rescan() { PresenceMonitor.shared.rescan(); refresh() }

    /// 现在这一刻如果锁屏，会不会自动解锁
    var unlockPrediction: (text: String, ok: Bool) {
        // 和场里那个点、列表那一行同源，否则会出现"点在外环却说要解锁"
        let live = devices.first(where: { $0.primary })?.rssi ?? bestRSSI
        guard let best = live else {
            return ("还没收到任何信任设备的信号", false)
        }
        if best >= unlockThreshold {
            return ("此刻若锁屏 · 会自动解锁（当前 \(best) ≥ \(unlockThreshold) dBm）", true)
        }
        return ("此刻若锁屏 · 不会自动解锁（当前 \(best) < \(unlockThreshold) dBm）", false)
    }
}
