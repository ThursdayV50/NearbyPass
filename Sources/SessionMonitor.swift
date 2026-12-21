// SessionMonitor.swift — 会话锁屏状态
//
// Phase 0 已验证的判据：
//   CGSessionCopyCurrentDictionary()["CGSSessionScreenIsLocked"]
//   未锁屏时该键【不存在】，锁屏时 = true
import Foundation
import CoreGraphics
import AppKit

enum SessionState: String {
    case locked   = "已锁屏"
    case unlocked = "已解锁"
    case unknown  = "未知"
}

final class SessionMonitor {

    static let shared = SessionMonitor()

    private(set) var state: SessionState = .unknown

    /// 状态变化（含首次）
    var onChange: ((SessionState) -> Void)?
    /// 刚刚锁屏
    var onLock: (() -> Void)?
    /// 刚刚解锁
    var onUnlock: (() -> Void)?
    /// 显示器进入休眠（黑屏）
    var onDisplaySleep: (() -> Void)?
    /// 显示器被唤醒（点亮）
    var onDisplayWake: (() -> Void)?

    private var timer: Timer?
    private var tokens: [NSObjectProtocol] = []
    private var workspaceTokens: [NSObjectProtocol] = []

    private init() {}

    // MARK: - 静态查询

    static var screenIsLocked: Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    static var isOnConsole: Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["kCGSSessionOnConsoleKey"] as? Bool) ?? false
    }

    /// 所有在线显示器是否均处于休眠黑屏状态（兼容单屏与外接多屏）
    static var displayAsleep: Bool {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        if CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success, count > 0 {
            return displays.prefix(Int(count)).allSatisfy { CGDisplayIsAsleep($0) != 0 }
        }
        return CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    /// 唤醒显示器（黑屏时锁屏界面不接收合成键盘事件）
    static func wakeDisplay() {
        guard displayAsleep else { return }
        Log.info("显示器休眠，发送唤醒")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        p.arguments = ["-u", "-t", "1"]
        try? p.run()
    }

    // MARK: - 生命周期

    func start() {
        // 初始状态静默设置，不触发回调
        state = SessionMonitor.screenIsLocked ? .locked : .unlocked
        Log.info("会话初始状态: \(state.rawValue)（屏幕锁=\(SessionMonitor.screenIsLocked)）")

        let center = DistributedNotificationCenter.default()
        for (name, isLock) in [("com.apple.screenIsLocked", true),
                               ("com.apple.screenIsUnlocked", false)] {
            let t = center.addObserver(
                forName: Notification.Name(name),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Log.debug("收到分布式通知 \(name)")
                self?.apply(locked: isLock)
            }
            tokens.append(t)
        }

        let ws = NSWorkspace.shared.notificationCenter
        let sleepTok = ws.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Log.debug("显示器已休眠")
            self?.onDisplaySleep?()
        }
        let wakeTok = ws.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Log.debug("显示器已唤醒")
            self?.onDisplayWake?()
        }
        workspaceTokens = [sleepTok, wakeTok]

        // 分布式通知已实时推送锁屏/解锁；兜底轮询降频到 2 秒并允许系统合并唤醒
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        let center = DistributedNotificationCenter.default()
        tokens.forEach { center.removeObserver($0) }
        tokens.removeAll()
        let ws = NSWorkspace.shared.notificationCenter
        workspaceTokens.forEach { ws.removeObserver($0) }
        workspaceTokens.removeAll()
    }

    // MARK: - 内部

    private func refresh() {
        apply(locked: SessionMonitor.screenIsLocked)
    }

    private func apply(locked: Bool) {
        let new: SessionState = locked ? .locked : .unlocked
        guard new != state else { return }
        let old = state
        state = new
        Log.info("会话状态: \(old.rawValue) → \(new.rawValue)")

        if new == .locked { onLock?() }
        if old == .locked && new == .unlocked { onUnlock?() }
        onChange?(new)
    }
}
