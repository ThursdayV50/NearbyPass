// A trial uses monotonic seconds. Each segment only counts discoveries delivered during that segment.
import Foundation

struct BroadcastTrial {
    enum Phase: String {
        case discovery = "寻找手机"
        case awake = "亮屏基线"
        case screenOff = "息屏静置"
        case away = "带手机离开"
        case returned = "回到桌边"
    }

    struct Segment {
        let phase: Phase
        let start: TimeInterval
        private(set) var first: TimeInterval?
        private(set) var last: TimeInterval?
        private(set) var count = 0
        private var longestCompletedGap: TimeInterval = 0
        fileprivate var end: TimeInterval?

        init(_ phase: Phase, at start: TimeInterval) {
            self.phase = phase
            self.start = start
        }

        mutating func receive(at time: TimeInterval) {
            longestCompletedGap = max(longestCompletedGap, time - (last ?? start))
            if first == nil { first = time }
            last = time
            count += 1
        }

        func elapsed(at now: TimeInterval) -> TimeInterval { (end ?? now) - start }

        func longestSilence(at now: TimeInterval) -> TimeInterval {
            max(longestCompletedGap, (end ?? now) - (last ?? start))
        }
    }

    let started: Date
    private(set) var segments: [Segment]
    private(set) var targetID: String?
    private(set) var classicName: String?
    private(set) var usesClassic = false
    var sampleName: String { usesClassic ? "可达记录" : "广播" }
    private(set) var targetName: String?
    private(set) var finishReason: String?
    var current: Segment { segments[segments.count - 1] }
    var isRunning: Bool { finishReason == nil }

    init(date: Date, time: TimeInterval) {
        started = date
        segments = [Segment(.discovery, at: time)]
    }

    mutating func useClassicName(_ name: String?) {
        guard isRunning, current.phase == .discovery else { return }
        classicName = name
    }

    var displayName: String? { classicName ?? targetName }

    mutating func select(id: String, name: String, classic: Bool = false, at time: TimeInterval) {
        guard isRunning, current.phase == .discovery else { return }
        usesClassic = classic
        if classic { classicName = nil }
        targetID = id
        targetName = name
        transition(to: .awake, at: time)
    }

    mutating func mark(_ phase: Phase, at time: TimeInterval) {
        guard isRunning else { return }
        switch (current.phase, phase) {
        case (.awake, .screenOff), (.screenOff, .away), (.away, .returned), (.returned, .away):
            transition(to: phase, at: time)
        default:
            break
        }
    }

    private mutating func transition(to phase: Phase, at time: TimeInterval) {
        segments[segments.count - 1].end = time
        segments.append(Segment(phase, at: time))
    }

    mutating func receive(id: String, at time: TimeInterval) {
        guard isRunning, targetID == id else { return }
        segments[segments.count - 1].receive(at: time)
    }

    mutating func finish(_ reason: String, at time: TimeInterval) {
        guard isRunning else { return }
        segments[segments.count - 1].end = time
        finishReason = reason
    }

    static func seconds(_ value: TimeInterval) -> String {
        String(format: "%.1f 秒", value)
    }

    func report(appVersion: String, system: String) -> String {
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var lines = [
            "NearbyPass · 手机广播检测", "开始时间　" + format.string(from: started),
            "NearbyPass " + appVersion + " · " + system,
            "目标设备　" + (targetName ?? "观察期间未选定目标"),
            "结束原因　" + (finishReason ?? "检测中"), "",
            "时间相对检测开始。息屏、离开和回到桌边由测试者标记。"
        ]
        if usesClassic {
            lines.append("检测方式　经典蓝牙。每约 30 秒查找一次；已有连接时每秒检查连接状态。")
            lines.append("可达记录来自本次发现或有效连接。息屏后手机可能停止被发现，回桌时间含轮询等待。")
        }
        if let classicName {
            lines.append("经典蓝牙查询名称　" + classicName)
            if let targetID {
                lines.append("测试者手动对应的 BLE 条目　" + (targetName ?? "") + " · " + String(targetID.prefix(8)))
            } else {
                lines.append("已取得经典蓝牙名称，尚未确认对应的 BLE 广播。")
            }
        }
        for (index, segment) in segments.enumerated() {
            guard let end = segment.end else { continue }
            let duration = Self.seconds(segment.elapsed(at: end))
            let offset = Self.seconds(segment.start - segments[0].start)
            lines.append("\n+\(offset)　\(segment.phase.rawValue)（\(duration)）")
            guard segment.phase != .discovery else { continue }
            lines.append("收到目标\(sampleName)　\(segment.count) 次")
            if segment.phase == .screenOff {
                lines.append("最长连续未收到\(sampleName)　" + Self.seconds(segment.longestSilence(at: end)))
            }
            if segment.phase == .returned {
                let away = segments[index - 1]
                let quiet = segment.start - (away.last ?? away.start)
                lines.append("离开阶段截至回桌标记连续无\(sampleName)　" + Self.seconds(quiet))
                if away.longestSilence(at: segment.start) < 60 {
                    lines.append("离开阶段未观察到连续 60 秒的中断，本轮只反映标记后的\(sampleName)间隔。")
                }
                if let first = segment.first {
                    lines.append("回桌标记后首次收到同一设备\(sampleName)　" + Self.seconds(first - segment.start))
                } else {
                    lines.append("截至本轮结束仍未收到同一设备\(sampleName)，已等待 " + duration)
                }
            }
        }
        if targetID != nil && !segments.contains(where: { $0.phase == .returned }) {
            lines.append("\n回桌识别　未测试")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
