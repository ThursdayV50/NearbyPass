// AutoLockPolicy.swift — 自动锁屏防误锁状态机（纯逻辑，便于独立单元测试）
//
// 解决两类真实场景下的「反锁 / 打断」问题：
//   1. 手动无设备解锁保护（与 LockReasonTracker 的手动锁屏保护镜像对称）：
//      手机没电、忘带或丢失时，设备一直处于离开/过渡态；用户手动输密码或用指纹解锁后，
//      绝不能立马或倒计时反锁，必须挂起自动锁屏，直到信任设备重新回到「在场」才恢复。
//   2. 键鼠活跃保护：
//      手机原本在桌上、工作途中突然没电断连，只要检测到用户最近数秒内仍有真实键鼠操作，
//      就暂缓锁屏并重置倒计时，避免打字写东西时突然黑屏上锁。
import Foundation

struct AutoLockPolicy {
    enum Action: Equatable {
        case none
        case startCountdown(delay: TimeInterval)
        case cancelCountdown
        case deferForActiveInput
        case lockNow
    }

    /// 无信任设备在场时手动解锁触发的保护标记：true 期间挂起自动锁屏，直到设备再次 .present
    private(set) var manualUnlockProtected = false
    /// 离开倒计时起点（单调时钟秒）
    private(set) var absentSince: TimeInterval?
    /// 当前是否处于因键鼠活跃而推迟锁屏的状态（用于防日志刷屏）
    private(set) var deferredForInput = false
    /// 距离上次键鼠输入小于此秒数时，认为人正在操作电脑，不打断锁屏
    let activeInputGrace: TimeInterval

    init(activeInputGrace: TimeInterval = 5.0) {
        self.activeInputGrace = activeInputGrace
    }

    /// 屏幕由锁屏变为解锁时调用。返回是否新进入了「手动无设备解锁保护」。
    @discardableResult
    mutating func onUnlock(presence: ClassicCombinedPresence, wasAutoUnlock: Bool) -> Bool {
        resetCountdown()
        if !wasAutoUnlock && (presence == .absent || presence == .deadzone) {
            let changed = !manualUnlockProtected
            manualUnlockProtected = true
            return changed
        }
        if presence == .present {
            manualUnlockProtected = false
        }
        return false
    }

    /// 屏幕进入锁屏时清理倒计时与上一次会话保护标记（下次解锁时按当时在场状态重新判断）。
    mutating func onLock() {
        resetCountdown()
        manualUnlockProtected = false
    }

    /// 蓝牙在场状态变化时调用。返回是否因设备重新在场而解除了手动解锁保护。
    @discardableResult
    mutating func onPresenceChange(_ presence: ClassicCombinedPresence) -> Bool {
        if presence == .present && manualUnlockProtected {
            manualUnlockProtected = false
            resetCountdown()
            return true
        }
        return false
    }

    /// 每秒评估一次自动锁屏动作。
    mutating func evaluate(
        now: TimeInterval,
        enabled: Bool,
        paused: Bool,
        unlocked: Bool,
        busy: Bool,
        presence: ClassicCombinedPresence,
        delay: TimeInterval,
        idleSeconds: TimeInterval
    ) -> Action {
        guard enabled, !paused, unlocked else {
            resetCountdown()
            return .none
        }
        guard !busy else { return .none }

        if presence == .present {
            manualUnlockProtected = false
        }
        if manualUnlockProtected {
            resetCountdown()
            return .none
        }

        // .unknown 表示蓝牙关闭或尚未配置设备，绝不锁屏；.present / .deadzone 取消倒计时
        guard presence == .absent else {
            let hadCountdown = absentSince != nil
            resetCountdown()
            return hadCountdown ? .cancelCountdown : .none
        }

        // 人正在敲键盘或动鼠标：重置倒计时并暂缓，避免手机突然没电时把正在工作的屏幕锁掉
        if idleSeconds < activeInputGrace {
            absentSince = nil
            if !deferredForInput {
                deferredForInput = true
                return .deferForActiveInput
            }
            return .none
        }
        deferredForInput = false

        if let start = absentSince {
            if now - start >= delay {
                resetCountdown()
                return .lockNow
            }
            return .none
        }

        if delay <= 0 {
            return .lockNow
        }
        absentSince = now
        return .startCountdown(delay: delay)
    }

    mutating func resetCountdown() {
        absentSince = nil
        deferredForInput = false
    }
}
