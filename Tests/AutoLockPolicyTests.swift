import Foundation

@main
struct AutoLockPolicyTests {
    static func main() {
        // 1. 手机没电/丢失时手动输密码解锁：即便延迟为 0 且长时间不碰键鼠，也绝不反锁
        var p1 = AutoLockPolicy(activeInputGrace: 5)
        precondition(p1.onUnlock(presence: .absent, wasAutoUnlock: false) == true)
        precondition(p1.manualUnlockProtected == true)
        precondition(p1.evaluate(now: 10, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 0, idleSeconds: 100) == .none)
        precondition(p1.evaluate(now: 3600, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 45, idleSeconds: 3600) == .none)

        // 2. 信任设备重新回到附近（.present）后自动解除保护，之后再离开可正常自动锁屏
        precondition(p1.onPresenceChange(.present) == true)
        precondition(p1.manualUnlockProtected == false)
        precondition(p1.evaluate(now: 3610, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 20, idleSeconds: 10) == .startCountdown(delay: 20))
        precondition(p1.evaluate(now: 3625, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 20, idleSeconds: 25) == .none)
        precondition(p1.evaluate(now: 3630, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 20, idleSeconds: 30) == .lockNow)

        // 3. 过渡区（.deadzone）手动解锁同样受保护，掉到 .absent 也不会反锁
        var p2 = AutoLockPolicy(activeInputGrace: 5)
        precondition(p2.onUnlock(presence: .deadzone, wasAutoUnlock: false) == true)
        precondition(p2.evaluate(now: 100, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 0, idleSeconds: 60) == .none)
        // 设备回来后解除
        precondition(p2.evaluate(now: 120, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .present, delay: 0, idleSeconds: 60) == .none)
        precondition(p2.manualUnlockProtected == false)

        // 4. NearbyPass 自动解锁不触发手动解锁保护；手机在场时手动解锁也不触发保护
        var p3 = AutoLockPolicy(activeInputGrace: 5)
        precondition(p3.onUnlock(presence: .deadzone, wasAutoUnlock: true) == false)
        precondition(p3.manualUnlockProtected == false)
        precondition(p3.onUnlock(presence: .present, wasAutoUnlock: false) == false)
        precondition(p3.manualUnlockProtected == false)

        // 5. 手机在桌上突然没电，但人正在敲键盘/动鼠标：暂缓锁屏且不重复刷日志
        var p4 = AutoLockPolicy(activeInputGrace: 5)
        precondition(p4.evaluate(now: 10, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 15, idleSeconds: 0.4) == .deferForActiveInput)
        precondition(p4.evaluate(now: 12, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 15, idleSeconds: 1.2) == .none)
        // 真正停手离开后才开始倒计时
        precondition(p4.evaluate(now: 20, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 15, idleSeconds: 6.0) == .startCountdown(delay: 15))
        // 倒计时中途又敲了键盘 → 重置倒计时并暂缓
        precondition(p4.evaluate(now: 30, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 15, idleSeconds: 0.2) == .deferForActiveInput)
        precondition(p4.absentSince == nil)
        // 再次停手超过延迟后才锁屏
        precondition(p4.evaluate(now: 40, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 15, idleSeconds: 8.0) == .startCountdown(delay: 15))
        precondition(p4.evaluate(now: 55, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 15, idleSeconds: 23.0) == .lockNow)

        // 6. 延迟为 0 时：正在拖滑块/操作鼠标不误锁，停手后立刻锁屏
        var p5 = AutoLockPolicy(activeInputGrace: 5)
        precondition(p5.evaluate(now: 10, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 0, idleSeconds: 0.5) == .deferForActiveInput)
        precondition(p5.evaluate(now: 16, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 0, idleSeconds: 5.5) == .lockNow)

        // 7. 倒计时中途设备回来取消倒计时；再次锁屏并无设备手动解锁仍受保护
        var p6 = AutoLockPolicy(activeInputGrace: 5)
        precondition(p6.evaluate(now: 10, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 30, idleSeconds: 10) == .startCountdown(delay: 30))
        precondition(p6.evaluate(now: 20, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .present, delay: 30, idleSeconds: 20) == .cancelCountdown)
        p6.onLock()
        precondition(p6.onUnlock(presence: .absent, wasAutoUnlock: false) == true)
        precondition(p6.evaluate(now: 100, enabled: true, paused: false, unlocked: true, busy: false,
                                 presence: .absent, delay: 0, idleSeconds: 50) == .none)

        print("自动锁屏手动解锁保护与键鼠活跃防误锁测试通过")
    }
}
