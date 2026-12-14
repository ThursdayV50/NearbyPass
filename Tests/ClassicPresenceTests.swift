import Foundation

@main
struct ClassicPresenceTests {
    static func main() {
        var phone = ClassicObservation()
        for time in [10.0, 40, 70] { phone.completeWithoutResponse(at: time) }
        precondition(phone.state(at: 72) == .pending)
        phone.receive(at: 80)
        precondition(phone.state(at: 110) == .reachable && phone.state(at: 126) == .pending)
        phone.completeWithoutResponse(at: 115)
        precondition(phone.state(at: 116) == .pending)
        phone.completeWithoutResponse(at: 145)
        phone.interrupt()
        phone.completeWithoutResponse(at: 175)
        phone.completeWithoutResponse(at: 205)
        precondition(phone.state(at: 205) == .pending)
        phone.completeWithoutResponse(at: 235)
        precondition(phone.state(at: 236) == .missing && phone.state(at: 296) == .pending)
        phone.completeWithoutResponse(at: 310)
        precondition(phone.state(at: 310) == .pending)
        phone.receive(at: 312)
        precondition(phone.state(at: 313) == .reachable)

        // 地址归一化
        precondition(ClassicObservation.normalizeAddress("aa:bb:cc:dd:ee:ff ") == "AA-BB-CC-DD-EE-FF")
        precondition(ClassicObservation.deviceID("aa:bb:cc:dd:ee:ff") == "classic:AA-BB-CC-DD-EE-FF")

        // ClassicSignal 有效值校验、EMA 平滑与断连恢复重置
        precondition(ClassicSignal.validRSSI(127) == nil)
        precondition(ClassicSignal.validRSSI(0) == nil)
        precondition(ClassicSignal.validRSSI(-128) == nil)
        precondition(ClassicSignal.validRSSI(-58) == -58)

        let t0 = Date(timeIntervalSince1970: 1000)
        var sig = ClassicSignal(rssi: -88, at: t0, historyLength: 3)
        precondition(sig.emaRSSI == -88 && sig.history.count == 3)
        sig.update(rssi: -68, at: t0.addingTimeInterval(2), alpha: 0.3, resetAfter: 20)
        precondition(sig.rawRSSI == -68 && abs(sig.emaRSSI - (-82.0)) < 0.001)
        // 断连 30 秒后重新连回桌边：直接重置 EMA 为新值，不被旧的 -82 拖慢
        sig.update(rssi: -54, at: t0.addingTimeInterval(32), alpha: 0.3, resetAfter: 20)
        precondition(sig.rawRSSI == -54 && sig.emaRSSI == -54)
        sig.appendHistory(at: t0.addingTimeInterval(33), freshWindow: 20, limit: 3)
        precondition(sig.history == [nil, nil, -54])
        sig.appendHistory(at: t0.addingTimeInterval(60), freshWindow: 20, limit: 3)
        precondition(sig.history == [nil, -54, nil])

        // 探测策略：锁屏更快；Page Timeout 不再重复发 Name Request，快速失败才降级
        precondition(ClassicProbePolicy.interval(screenLocked: true) < ClassicProbePolicy.interval(screenLocked: false))
        precondition(!ClassicProbePolicy.shouldFallbackToNameRequest(status: 0, elapsed: 0.1))
        precondition(!ClassicProbePolicy.shouldFallbackToNameRequest(status: 0x04, elapsed: 0.5))
        precondition(!ClassicProbePolicy.shouldFallbackToNameRequest(status: -536870186, elapsed: 0.5))
        precondition(!ClassicProbePolicy.shouldFallbackToNameRequest(status: -536870212, elapsed: 3.5))
        precondition(ClassicProbePolicy.shouldFallbackToNameRequest(status: -536870212, elapsed: 0.3))

        // 合并判定：带 RSSI 的经典设备走 signalState（弱信号不会误判为在场），纯可达性设备才走 reachabilityStates
        precondition(ClassicCombinedPresence.combine(hasSignalTargets: true, signalState: .absent, reachabilityStates: []) == .absent)
        precondition(ClassicCombinedPresence.combine(hasSignalTargets: true, signalState: .present, reachabilityStates: []) == .present)
        precondition(ClassicCombinedPresence.combine(hasSignalTargets: false, signalState: .unknown, reachabilityStates: [.reachable]) == .present)
        precondition(ClassicCombinedPresence.combine(hasSignalTargets: false, signalState: .unknown, reachabilityStates: [.missing]) == .absent)
        precondition(ClassicCombinedPresence.combine(hasSignalTargets: false, signalState: .unknown, reachabilityStates: [.pending]) == .unknown)
        precondition(ClassicCombinedPresence.combine(hasSignalTargets: true, signalState: .absent, reachabilityStates: [.pending]) == .unknown)
        precondition(ClassicCombinedPresence.combine(hasSignalTargets: true, signalState: .present, reachabilityStates: [.missing]) == .present)

        print("经典蓝牙在场、信号与探测策略测试通过")
    }
}
