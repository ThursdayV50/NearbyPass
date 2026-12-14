import Foundation

/// A classic radio observation. Tracks reachability across active probes or connections.
struct ClassicObservation {
    static let interval: TimeInterval = 30
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private(set) var lastSeen: TimeInterval?
    private var lastMiss: TimeInterval?
    private var misses = 0

    enum State: String {
        case reachable = "可达"
        case pending = "待确认"
        case missing = "持续未发现"
    }

    mutating func receive(at time: TimeInterval) {
        lastSeen = time
        misses = 0
        lastMiss = nil
    }

    mutating func completeWithoutResponse(at time: TimeInterval) {
        guard lastSeen != nil else { return }
        if let lastMiss, time - lastMiss > Self.interval * 2 { misses = 0 }
        misses += 1
        lastMiss = time
    }

    mutating func interrupt() {
        misses = 0
        lastMiss = nil
    }

    func state(at time: TimeInterval) -> State {
        guard let lastSeen else { return .pending }
        if misses == 0 && time - lastSeen < Self.interval + 15 { return .reachable }
        if misses >= 3, time - lastSeen >= Self.interval * 2,
           let lastMiss, time - lastMiss < Self.interval * 2 { return .missing }
        return .pending
    }

    static func normalizeAddress(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "-")
            .uppercased()
    }

    static func deviceID(_ address: String) -> String { "classic:" + normalizeAddress(address) }
    static func isClassic(_ id: String) -> Bool { id.hasPrefix("classic:") }
    static func address(_ id: String) -> String { String(id.dropFirst("classic:".count)) }
}

/// 经典蓝牙连接期间读到的实时 RSSI（来自 IOBluetoothDevice.rawRSSI()）
struct ClassicSignal: Equatable {
    var rawRSSI: Int
    var emaRSSI: Double
    var lastSeen: Date
    var history: [Int?]

    /// IOBluetoothDevice.rawRSSI() 不可用或未连接时返回 +127。
    static func validRSSI(_ value: Int) -> Int? {
        guard value != 127, value < 0, value >= -127 else { return nil }
        return value
    }

    init(rssi: Int, at now: Date, historyLength: Int = 60) {
        self.rawRSSI = rssi
        self.emaRSSI = Double(rssi)
        self.lastSeen = now
        self.history = Array(repeating: nil, count: max(0, historyLength))
    }

    mutating func update(rssi: Int, at now: Date, alpha: Double, resetAfter: TimeInterval) {
        rawRSSI = rssi
        if now.timeIntervalSince(lastSeen) >= resetAfter {
            // 断连或离开后再连回时直接重置 EMA，避免被旧的弱信号拖慢解锁
            emaRSSI = Double(rssi)
        } else {
            emaRSSI = alpha * Double(rssi) + (1 - alpha) * emaRSSI
        }
        lastSeen = now
    }

    mutating func appendHistory(at now: Date, freshWindow: TimeInterval, limit: Int) {
        let fresh = now.timeIntervalSince(lastSeen) < freshWindow
        history.append(fresh ? Int(emaRSSI.rounded()) : nil)
        if history.count > limit {
            history.removeFirst(history.count - limit)
        }
    }
}

/// 经典蓝牙主动探测策略（纯逻辑，便于单测）
enum ClassicProbePolicy {
    /// 锁屏时探测更勤，人走回桌边能尽快重连并解锁
    static let lockedInterval: TimeInterval = 6
    /// 解锁态未连接时的探测间隔（小于 20s freshWindow，即使安卓自动断掉空闲 ACL 也能无缝续上）
    static let unlockedInterval: TimeInterval = 12
    /// 寻呼超时 4.0 秒（蓝牙槽位 0.625ms × 6400 = 4.0s，覆盖休眠手机 Page Scan 窗口）
    static let pageTimeoutSlots: UInt16 = 6400
    /// 防止底层回调丢失的兜底超时
    static let safetyTimeout: TimeInterval = 10
    /// 若某台已配对设备拒绝裸 ACL 连接但响应 remoteNameRequest，冷却一段时间再试建连
    static let openConnectionCooldown: TimeInterval = 60

    static func interval(screenLocked: Bool) -> TimeInterval {
        screenLocked ? lockedInterval : unlockedInterval
    }

    /// 判断 openConnection 失败后是否值得立刻降级到 remoteNameRequest。
    /// Page Timeout 说明对方无线电无响应（人不在）；快速失败才可能是设备在附近但拒绝空 ACL。
    static func shouldFallbackToNameRequest(status: Int32, elapsed: TimeInterval) -> Bool {
        guard status != 0 else { return false }
        let kIOReturnTimeoutCode: Int32 = -536870186 // 0xE00002D6
        let hciPageTimeout: Int32 = 0x04
        if elapsed >= 2.5 || status == kIOReturnTimeoutCode || (status & 0xFF) == hciPageTimeout {
            return false
        }
        return true
    }
}

/// 合并「有 RSSI 的设备状态」与「仅靠可达性的经典蓝牙状态」
enum ClassicCombinedPresence: Equatable {
    case present
    case deadzone
    case absent
    case unknown

    static func combine(
        hasSignalTargets: Bool,
        signalState: ClassicCombinedPresence,
        reachabilityStates: [ClassicObservation.State]
    ) -> ClassicCombinedPresence {
        if reachabilityStates.contains(.reachable) { return .present }
        if reachabilityStates.isEmpty || signalState == .present || signalState == .deadzone {
            return signalState
        }
        if reachabilityStates.contains(.pending) || (hasSignalTargets && signalState == .unknown) {
            return .unknown
        }
        return .absent
    }
}
