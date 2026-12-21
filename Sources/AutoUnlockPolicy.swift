// AutoUnlockPolicy.swift — 自动解锁的显示器唤醒闸门（纯逻辑，便于独立单元测试）
//
// 当用户开启「屏幕休眠时不主动唤醒」后：
//   · 显示器处于休眠黑屏时，即使主设备信号达标也不触发 wakeDisplay / 解锁（防卧室半夜路过乱亮屏）；
//   · 一旦用户主动碰键鼠或开盖点亮屏幕，立刻放行自动解锁，且全程不再主动发起唤醒断言。
import Foundation

struct AutoUnlockDisplayGate {
    enum Decision: Equatable {
        case allow(wakeDisplay: Bool)
        case waitForManualWake(shouldLog: Bool)
    }

    /// 本次显示器休眠期间是否已经记录过一次等待日志（防每秒刷屏）
    private(set) var loggedSleepWait = false

    mutating func reset() {
        loggedSleepWait = false
    }

    mutating func evaluate(onlyWhenDisplayAwake: Bool, displayAsleep: Bool) -> Decision {
        guard onlyWhenDisplayAwake else {
            loggedSleepWait = false
            return .allow(wakeDisplay: true)
        }
        if displayAsleep {
            let shouldLog = !loggedSleepWait
            loggedSleepWait = true
            return .waitForManualWake(shouldLog: shouldLog)
        }
        loggedSleepWait = false
        return .allow(wakeDisplay: false)
    }
}
