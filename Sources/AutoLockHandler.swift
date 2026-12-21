// AutoLockHandler.swift — F3：人离开（蓝牙变弱）后自动锁屏
import Foundation
import CoreGraphics
import Carbon.HIToolbox

final class AutoLockHandler {

    static let shared = AutoLockHandler()

    private var policy = AutoLockPolicy(activeInputGrace: 5.0)
    private var timer: Timer?
    private(set) var busy = false

    /// 当前是否处于「无设备手动解锁保护」中（手机没电/忘带时手动输密码解锁，暂挂自动锁屏）
    var isManualUnlockProtected: Bool {
        policy.manualUnlockProtected
    }

    private init() {}

    func start() {
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        t.tolerance = 0.25
        RunLoop.main.add(t, forMode: .common)
        timer = t
        Log.info("自动锁屏已启用（延迟 \(Int(Settings.shared.autoLockDelay)) 秒）")
    }

    func onSessionLocked() {
        policy.onLock()
    }

    func onSessionUnlocked(presence: PresenceState, wasAutoUnlock: Bool) {
        if policy.onUnlock(presence: presence.asCombined, wasAutoUnlock: wasAutoUnlock) {
            Log.info("无信任设备在场时手动解锁（当前状态：\(presence.rawValue)），暂挂自动锁屏，直至设备重新在场")
        }
    }

    func onPresenceChange(_ presence: PresenceState) {
        if policy.onPresenceChange(presence.asCombined) {
            Log.info("信任设备已回到附近，解除手动解锁锁屏保护")
        }
    }

    private func tick() {
        let s = Settings.shared
        let presence = PresenceMonitor.shared.presence.asCombined
        // 只有在设备处于离开态且未被手动保护时，才查询 HID 键鼠空闲时长，日常在场零额外系统调用
        let idle = (presence == .absent && s.autoLockEnabled && !s.paused && !policy.manualUnlockProtected)
            ? LockReasonTracker.idleSeconds()
            : 0
        let action = policy.evaluate(
            now: ProcessInfo.processInfo.systemUptime,
            enabled: s.autoLockEnabled,
            paused: s.paused,
            unlocked: SessionMonitor.shared.state == .unlocked,
            busy: busy,
            presence: presence,
            delay: s.autoLockDelay,
            idleSeconds: idle
        )

        switch action {
        case .none:
            break
        case .startCountdown(let delay):
            Log.info("检测到人已离开，\(Int(delay)) 秒后锁屏")
        case .cancelCountdown:
            Log.info("人又回来了，取消锁屏倒计时")
        case .deferForActiveInput:
            Log.info("检测到设备离开，但键鼠仍在操作中，暂缓自动锁屏")
        case .lockNow:
            if s.autoLockDelay <= 0 {
                Log.info("检测到人已离开，延迟为 0，立即锁屏")
            }
            fire()
        }
    }

    private func fire() {
        busy = true
        LockReasonTracker.shared.markSelfLock()
        Log.info("自动锁屏触发")
        postLockShortcut()

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self = self else { return }
            if SessionMonitor.screenIsLocked {
                Log.info("锁屏成功")
                self.busy = false
                return
            }
            Log.warn("Ctrl+Cmd+Q 未生效，尝试 osascript 退路")
            self.lockViaOsascript()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if SessionMonitor.screenIsLocked {
                    Log.info("锁屏成功（osascript）")
                    self.busy = false
                    return
                }
                Log.error("锁屏失败，最后尝试 displaysleepnow")
                self.lockViaDisplaySleep()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    if SessionMonitor.screenIsLocked {
                        Log.info("锁屏成功（displaysleepnow）")
                    } else {
                        LockReasonTracker.shared.cancelSelfLock()
                        Log.error("所有锁屏方式均未生效")
                    }
                    self.busy = false
                }
            }
        }
    }

    /// Ctrl+Cmd+Q —— keyDown 与 keyUp 都必须带 flags
    private func postLockShortcut() {
        let src = CGEventSource(stateID: .hidSystemState)
        let q = CGKeyCode(kVK_ANSI_Q)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: q, keyDown: true) {
            down.flags = [.maskCommand, .maskControl]
            down.post(tap: .cghidEventTap)
        }
        usleep(20000)
        if let up = CGEvent(keyboardEventSource: src, virtualKey: q, keyDown: false) {
            up.flags = [.maskCommand, .maskControl]
            up.post(tap: .cghidEventTap)
        }
    }

    private func lockViaOsascript() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "tell application \"System Events\" to key code 12 using {command down, control down}"]
        try? p.run()
    }

    private func lockViaDisplaySleep() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        try? p.run()
    }
}
