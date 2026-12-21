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
    var ageSeconds: Int
    var hasRecentBroadcast: Bool
    var trusted: Bool
    var primary: Bool
    var unknownName: Bool
    var resolving: Bool
    var kind: DeviceKind = .unknown
    var classicState: ClassicObservation.State?
    var classicPaired = false
    var classicConnected = false
    var isClassic: Bool { ClassicObservation.isClassic(id) }
    var canBePrimary: Bool { !isClassic || classicPaired || primary || rssi != nil }

    var broadcastAgeText: String {
        if isClassic {
            if classicConnected { return "已连接" }
            return ageSeconds == 0 ? "刚测到信号" : "\(ageSeconds) 秒前"
        }
        return ageSeconds == 0 ? "刚收到广播" : "\(ageSeconds) 秒前"
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case devices
    case automation
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .devices:     return "设备"
        case .automation:  return "自动化"
        case .general:     return "通用"
        }
    }

    var symbol: String {
        switch self {
        case .devices:     return "iphone.radiowaves.left.and.right"
        case .automation:  return "bolt.fill"
        case .general:     return "gearshape"
        }
    }

    var shortcutKey: KeyEquivalent {
        switch self {
        case .devices:     return "1"
        case .automation:  return "2"
        case .general:     return "3"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // 导航与顶部
    @Published var selectedTab: SettingsTab = .devices
    @Published var presenceText: String = "未知"
    @Published var presenceState: PresenceState = .unknown
    @Published var presenceDot: Color = .gray
    @Published var bestRSSI: Int? = nil
    @Published var paused = false
    @Published var showInMenuBar = Settings.shared.showInMenuBar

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

    /// 主列表展示的设备：已勾选/主设备、经典蓝牙以及有可读名称的 BLE 设备
    var namedDisplayDevices: [DeviceVM] {
        let named = displayDevices.filter { !$0.unknownName || $0.trusted || $0.primary || $0.isClassic }
        let pinned = named.filter { $0.primary || $0.trusted }
        let rest = named.filter { !$0.primary && !$0.trusted }
        return pinned + rest
    }

    /// 未勾选且无可读名称的 BLE 广播，默认折叠在底部，展开后按信号由近到远排序
    var unnamedDisplayDevices: [DeviceVM] {
        displayDevices
            .filter { $0.unknownName && !$0.trusted && !$0.primary && !$0.isClassic }
            .sorted { a, b in
                let ar = a.rssi ?? -999
                let br = b.rssi ?? -999
                if ar != br { return ar > br }
                return a.id < b.id
            }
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
    @Published var unlockOnlyWhenDisplayAwake = Settings.shared.unlockOnlyWhenDisplayAwake
    @Published var autoLock = Settings.shared.autoLockEnabled
    @Published var cooldown: Double = Settings.shared.authCooldown
    @Published var delay: Double = Settings.shared.autoLockDelay

    // 权限 / 状态
    @Published var axTrusted = false
    @Published var hasPassword = false
    @Published var keychainBlocked = false
    @Published var manualUnlockProtected = false
    @Published var manualLockProtected = false
    @Published private(set) var bluetoothState: CBManagerState = .unknown
    @Published var launchAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
    @Published var loginItemNeedsApproval = LoginItem.needsApproval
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
    private var lastSystemCheck: TimeInterval = 0

    private init() {}

    func start() {
        lastSystemCheck = 0
        refresh()
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        // 使用 .default 而非 .common：触控板滚动或拖滑块（eventTracking 模式）时自动避让，
        // 避免每秒触发整页 SwiftUI diff 导致滚动掉帧，停手后立刻恢复刷新。
        RunLoop.main.add(t, forMode: .default)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let s = Settings.shared
        let p = PresenceMonitor.shared
        let now = Date()

        let nextPresenceText = p.presence.rawValue
        if presenceText != nextPresenceText { presenceText = nextPresenceText }
        if presenceState != p.presence {
            presenceState = p.presence
            presenceDot = Self.dot(for: p.presence)
        }
        let nextBestRSSI = p.bestTrustedRSSI()
        if bestRSSI != nextBestRSSI { bestRSSI = nextBestRSSI }
        if paused != s.paused { paused = s.paused }
        if showInMenuBar != s.showInMenuBar { showInMenuBar = s.showInMenuBar }
        if bluetoothState != p.bluetoothState { bluetoothState = p.bluetoothState }

        // SMAppService / AX TCC 属于同步系统 IPC，降频到每 4 秒检查一次，避免阻塞主线程渲染帧
        let uptime = ProcessInfo.processInfo.systemUptime
        if uptime - lastSystemCheck >= 4.0 {
            lastSystemCheck = uptime
            let needsApproval = LoginItem.needsApproval
            let loggedIn = LoginItem.isEnabled || needsApproval
            if launchAtLogin != loggedIn { launchAtLogin = loggedIn }
            if loginItemNeedsApproval != needsApproval { loginItemNeedsApproval = needsApproval }
            let ax = AX.isTrusted
            if axTrusted != ax { axTrusted = ax }
        }

        let ble: [DeviceVM] = p.allDevices().map { d in
            let age = now.timeIntervalSince(d.lastSeen)
            let live = p.isFresh(d.id) ? d.rawRSSI : nil
            let shown: Int? = live ?? (age < p.staleThreshold ? Int(d.emaRSSI.rounded()) : nil)
            return DeviceVM(
                id: d.id,
                name: p.displayName(d.id),
                rssi: shown,
                ageSeconds: max(0, Int(age)),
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
                let paired = ClassicNameLookup.resolveDevice(address: address)?.isPaired() == true
                classics.append(.init(id: address, name: s.learnedName(id) ?? "经典蓝牙设备", paired: paired))
            }
        }
        let classicRows = classics.map { device in
            let id = ClassicObservation.deviceID(device.id)
            let observation = p.classicObservations[id]
            let connected = p.isClassicConnected(id) || device.connected
            let signalAge = p.lastSignalDate(id).map { now.timeIntervalSince($0) }
            let age = signalAge ?? observation?.lastSeen.map { ClassicObservation.now - $0 } ?? 0
            return DeviceVM(
                id: id,
                name: s.alias(id) ?? device.name,
                rssi: p.displayRSSI(id),
                ageSeconds: max(0, Int(age)),
                hasRecentBroadcast: p.isFresh(id),
                trusted: s.isTrusted(id),
                primary: s.primaryDeviceID == id,
                unknownName: false,
                resolving: false,
                kind: p.kind(id),
                classicState: observation?.state(at: ClassicObservation.now),
                classicPaired: device.paired,
                classicConnected: connected
            )
        }
        let all = classicRows + ble

        // 只留随身设备；已勾选的和当前主设备无论何时都保留，
        // 否则一旦被过滤掉，用户就没有入口取消勾选了。
        let filterOn = s.wearableOnly
        let visible = filterOn
            ? all.filter { $0.kind.isPresenceCapable || $0.trusted || $0.primary }
            : all
        // 随身设备排在前面，其余保持原有相对顺序（不按 RSSI 排，避免行每秒跳动）
        let nextDevices = visible.filter { $0.kind.isPresenceCapable }
            + visible.filter { !$0.kind.isPresenceCapable }
        if devices != nextDevices { devices = nextDevices }
        let nextHidden = all.count - visible.count
        if hiddenDeviceCount != nextHidden { hiddenDeviceCount = nextHidden }
        if wearableOnly != filterOn { wearableOnly = filterOn }

        let nextPrimaryWeak: Bool
        if let pid = s.primaryDeviceID, (p.device(pid) != nil || ClassicObservation.isClassic(pid)) {
            nextPrimaryWeak = !p.kind(pid).isPresenceCapable
        } else {
            nextPrimaryWeak = false
        }
        if primaryIsWeak != nextPrimaryWeak { primaryIsWeak = nextPrimaryWeak }
        let nextTrustedCount = s.trustedDeviceIDs.count
        if trustedCount != nextTrustedCount { trustedCount = nextTrustedCount }

        if unlockThreshold != s.unlockThreshold { unlockThreshold = s.unlockThreshold }
        if lockThreshold != s.lockThreshold { lockThreshold = s.lockThreshold }
        if autoFill != s.authFillEnabled { autoFill = s.authFillEnabled }
        if autoUnlock != s.autoUnlockEnabled { autoUnlock = s.autoUnlockEnabled }
        if unlockOnlyWhenDisplayAwake != s.unlockOnlyWhenDisplayAwake {
            unlockOnlyWhenDisplayAwake = s.unlockOnlyWhenDisplayAwake
        }
        if autoLock != s.autoLockEnabled { autoLock = s.autoLockEnabled }
        if cooldown != s.authCooldown { cooldown = s.authCooldown }
        if delay != s.autoLockDelay { delay = s.autoLockDelay }

        let nextHasPassword = KeychainStore.shared.hasPassword()
        if hasPassword != nextHasPassword { hasPassword = nextHasPassword }
        let nextKeychainBlocked = KeychainStore.shared.isAccessBlocked
        if keychainBlocked != nextKeychainBlocked { keychainBlocked = nextKeychainBlocked }
        let nextManualProtected = AutoLockHandler.shared.isManualUnlockProtected
        if manualUnlockProtected != nextManualProtected { manualUnlockProtected = nextManualProtected }
        let nextManualLockProtected = LockReasonTracker.shared.reason == .manual
        if manualLockProtected != nextManualLockProtected { manualLockProtected = nextManualLockProtected }
    }

    private static func dot(for p: PresenceState) -> Color {
        switch p {
        case .present:  return Theme.present
        case .deadzone: return Theme.caution
        case .absent:   return Theme.away
        case .unknown:  return Theme.ink3
        }
    }

    // MARK: - 动作

    func toggleTrust(_ id: String) {
        let s = Settings.shared
        let p = PresenceMonitor.shared
        let next = !s.isTrusted(id)
        s.setTrusted(id, next)
        if ClassicObservation.isClassic(id) {
            if next {
                if let device = p.classicLookup.device(forID: id) {
                    s.setLearnedName(id, device.name)
                }
                if s.primaryDeviceID == nil, p.canUseAsPrimary(id) {
                    s.primaryDeviceID = id
                }
            }
            p.syncClassicTargets()
        } else if next {
            if s.primaryDeviceID == nil { s.primaryDeviceID = id }
            p.requestRealName(id)
        }
        if !next, s.primaryDeviceID == nil {
            s.primaryDeviceID = s.trustedDeviceIDs.first { p.canUseAsPrimary($0) }
        }
        refresh()
    }

    func setPrimary(_ id: String) {
        guard PresenceMonitor.shared.canUseAsPrimary(id) else { return }
        Settings.shared.primaryDeviceID = id
        if !Settings.shared.isTrusted(id) {
            Settings.shared.setTrusted(id, true)
            if ClassicObservation.isClassic(id) {
                if let device = PresenceMonitor.shared.classicLookup.device(forID: id) {
                    Settings.shared.setLearnedName(id, device.name)
                }
                PresenceMonitor.shared.syncClassicTargets()
            }
        }
        refresh()
    }

    func setWearableOnly(_ on: Bool) {
        Settings.shared.wearableOnly = on
        refresh()
    }

    func setLaunchAtLogin(_ on: Bool) {
        if let err = LoginItem.set(on) {
            loginItemProblem = err
            Log.error("登录项设置失败：\(err)")
        } else {
            loginItemProblem = nil
            Log.info("登录项已\(on ? "启用" : "关闭")（\(LoginItem.statusText)）")
        }
        let needsApproval = LoginItem.needsApproval
        loginItemNeedsApproval = needsApproval
        launchAtLogin = LoginItem.isEnabled || needsApproval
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
    func setUnlockOnlyWhenDisplayAwake(_ v: Bool) {
        Settings.shared.unlockOnlyWhenDisplayAwake = v
        refresh()
    }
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

    /// 钥匙串访问曾被拒绝时，在后台线程重新触发一次系统钥匙串弹窗供用户点「始终允许」
    func retryKeychainAccess() {
        DispatchQueue.global(qos: .userInitiated).async {
            if let pw = KeychainStore.shared.load() {
                Log.shared.registerSecret(pw)
            }
            DispatchQueue.main.async {
                self.refresh()
            }
        }
    }

    /// 现在这一刻如果锁屏，会不会自动解锁
    var unlockPrediction: (text: String, ok: Bool) {
        if !autoUnlock {
            return ("锁屏后自动解锁已关闭", false)
        }
        if primaryName.isEmpty {
            return ("未设 ★ 主设备 · 锁屏不会自动解锁", false)
        }
        if manualLockProtected {
            return ("手动锁屏保护中 · 待离开后再回来恢复解锁", false)
        }
        // 和场里那个点、列表那一行同源，否则会出现"点在外环却说要解锁"
        let live = devices.first(where: { $0.primary })?.rssi ?? bestRSSI
        guard let best = live else {
            return ("还没收到 ★ 主设备的信号", false)
        }
        if best >= unlockThreshold {
            if unlockOnlyWhenDisplayAwake {
                return ("此刻若锁屏 · 亮屏后自动解锁（黑屏不唤醒）", true)
            }
            return ("此刻若锁屏 · 会自动解锁（当前 \(best) ≥ \(unlockThreshold) dBm）", true)
        }
        return ("此刻若锁屏 · 不会自动解锁（当前 \(best) < \(unlockThreshold) dBm）", false)
    }
}
