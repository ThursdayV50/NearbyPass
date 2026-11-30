// Compile with Sources/BroadcastTrial.swift and run the resulting executable.
import Foundation

@main
struct BroadcastTrialTests {
    static func main() {
        var test = BroadcastTrial(date: Date(timeIntervalSince1970: 0), time: 100)
        test.receive(id: "phone", at: 101)
        test.mark(.returned, at: 101)
        precondition(test.current.phase == .discovery && test.current.count == 0)
        test.select(id: "phone", name: "小米 17", at: 102)
        test.receive(id: "phone", at: 103)
        test.select(id: "other", name: "同名手机", at: 104)
        test.mark(.screenOff, at: 110)
        test.receive(id: "other", at: 150)
        precondition(test.current.count == 0 && test.current.longestSilence(at: 155) == 45)
        for time in [174.0, 186.0, 258.0] { test.receive(id: "phone", at: time) }
        precondition(test.current.count == 3 && test.current.longestSilence(at: 260) == 72)
        test.mark(.away, at: 356)
        precondition(test.segments[2].longestSilence(at: 1000) == 98)
        test.receive(id: "phone", at: 360)
        test.mark(.returned, at: 440)
        precondition(test.current.first == nil)
        test.receive(id: "other", at: 441)
        test.receive(id: "phone", at: 442.5)
        test.receive(id: "phone", at: 445)
        precondition(test.current.first == 442.5)
        test.mark(.away, at: 500)
        test.mark(.returned, at: 510)
        test.finish("Mac 蓝牙扫描中断", at: 525)
        test.receive(id: "phone", at: 550)
        test.mark(.away, at: 551)
        test.finish("重复结束", at: 600)
        let report = test.report(appVersion: "test", system: "macOS")
        for expected in ["98.0 秒", "2.5 秒", "80.0 秒", "已等待 15.0 秒", "只反映标记后",
                         "Mac 蓝牙扫描中断", "小米 17"] { precondition(report.contains(expected)) }
        precondition(!report.contains("重复结束") && test.current.count == 0)
        var silent = BroadcastTrial(date: Date(), time: 0)
        silent.select(id: "quiet", name: "手机", at: 2)
        silent.mark(.screenOff, at: 7)
        silent.finish("手动结束", at: 307)
        let noPackets = silent.report(appVersion: "test", system: "macOS")
        precondition(noPackets.contains("最长连续未收到广播　300.0 秒") && noPackets.contains("回桌识别　未测试"))
        var unknown = BroadcastTrial(date: Date(), time: 0)
        unknown.finish("手动结束", at: 70)
        let discovery = unknown.report(appVersion: "test", system: "macOS")
        precondition(discovery.contains("未选定目标") && discovery.contains("70.0 秒"))
        var lookup = BroadcastTrial(date: Date(), time: 0)
        lookup.useClassicName("OPPO R17 Pro")
        lookup.receive(id: "anonymous", at: 2)
        precondition(lookup.targetID == nil && lookup.current.count == 0)
        var referenceOnly = lookup
        referenceOnly.finish("结束", at: 3)
        precondition(referenceOnly.report(appVersion: "test", system: "macOS").contains("尚未确认对应的 BLE 广播"))
        lookup.select(id: "abc", name: "未知设备", at: 4)
        lookup.useClassicName("其他设备")
        lookup.receive(id: "OPPO R17 Pro", at: 5)
        lookup.receive(id: "abc", at: 6)
        precondition(lookup.displayName == "OPPO R17 Pro" && lookup.current.count == 1)
        lookup.finish("结束", at: 8)
        precondition(lookup.report(appVersion: "test", system: "macOS").contains("测试者手动对应的 BLE 条目　未知设备 · abc"))
        print("通过：目标隔离、息屏首尾断档、多次往返、无广播、部分报告和中断冻结")
    }
}
