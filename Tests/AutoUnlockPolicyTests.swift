import Foundation

@main
struct AutoUnlockPolicyTests {
    static func main() {
        var gate = AutoUnlockDisplayGate()

        // 1. 默认关闭「屏幕休眠时不主动唤醒」：无论显示器是否黑屏，都允许唤醒并解锁
        precondition(gate.evaluate(onlyWhenDisplayAwake: false, displayAsleep: true) == .allow(wakeDisplay: true))
        precondition(gate.evaluate(onlyWhenDisplayAwake: false, displayAsleep: false) == .allow(wakeDisplay: true))

        // 2. 开启后，显示器处于休眠黑屏时：阻止解锁，且仅首次打一条等待日志防刷屏
        precondition(gate.evaluate(onlyWhenDisplayAwake: true, displayAsleep: true) == .waitForManualWake(shouldLog: true))
        precondition(gate.loggedSleepWait == true)
        precondition(gate.evaluate(onlyWhenDisplayAwake: true, displayAsleep: true) == .waitForManualWake(shouldLog: false))
        precondition(gate.evaluate(onlyWhenDisplayAwake: true, displayAsleep: true) == .waitForManualWake(shouldLog: false))

        // 3. 用户手动点亮屏幕（displayAsleep == false）：立刻放行解锁，且不再主动发起唤醒断言
        precondition(gate.evaluate(onlyWhenDisplayAwake: true, displayAsleep: false) == .allow(wakeDisplay: false))
        precondition(gate.loggedSleepWait == false)

        // 4. 屏幕再次休眠后，重新进入等待并允许再记一次日志
        precondition(gate.evaluate(onlyWhenDisplayAwake: true, displayAsleep: true) == .waitForManualWake(shouldLog: true))
        gate.reset()
        precondition(gate.loggedSleepWait == false)
        precondition(gate.evaluate(onlyWhenDisplayAwake: true, displayAsleep: true) == .waitForManualWake(shouldLog: true))

        // 5. 运行中关闭该开关，立刻清掉等待标记并恢复可唤醒
        precondition(gate.evaluate(onlyWhenDisplayAwake: false, displayAsleep: true) == .allow(wakeDisplay: true))
        precondition(gate.loggedSleepWait == false)

        print("自动解锁显示器休眠不主动唤醒测试通过")
    }
}
