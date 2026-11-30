import SwiftUI
import UniformTypeIdentifiers

private struct BroadcastReport: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String

    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let value = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        text = value
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct BroadcastTestView: View {
    @ObservedObject private var test = BroadcastTest.shared
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var classic = BroadcastTest.shared.classicLookup
    @State private var selectedClassicAddress: String?
    @State private var candidate: DeviceReading?
    @State private var exporting = false
    @State private var report: BroadcastReport?
    @State private var savedFile: URL?
    @State private var restart = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("手机广播检测").font(Theme.text(19, .semibold))
            if let trial = test.trial {
                if trial.isRunning {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        VStack(alignment: .leading, spacing: 10) {
                            live(test.trial ?? trial, now: BroadcastTest.now)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    results(trial)
                }
            }
            if let error { Text(error).foregroundStyle(Theme.away) }
            if let savedFile {
                Button("在访达中显示报告") {
                    NSWorkspace.shared.activateFileViewerSelecting([savedFile])
                }
            }
            Divider()
            HStack {
                if test.isRunning {
                    Text("检测中 · 已暂停 NearbyPass 自动操作").foregroundStyle(Theme.ink2)
                    Spacer()
                    Button("结束并导出") {
                        test.finish("手动结束")
                        exportReport()
                    }
                } else {
                    if test.trial != nil {
                        Button("重新检测") {
                            if savedFile == nil { restart = true } else { start() }
                        }
                        Button("导出报告") { exportReport() }
                    } else {
                        Button("开始检测") { start() }
                    }
                    Spacer()
                    Button("关闭") {
                        dismiss()
                        if savedFile != nil { test.clearFinished() }
                    }
                }
            }
        }
        .font(Theme.text(12))
        .foregroundStyle(Theme.ink)
        .padding(22)
        .frame(width: 440)
        .background(Theme.sheet)
        .interactiveDismissDisabled(test.isRunning)
        .onAppear { if test.trial == nil { start() } }
        .alert("确认手机与 BLE 条目的对应关系", isPresented: Binding(
            get: { candidate != nil }, set: { if !$0 { candidate = nil } }
        ), presenting: candidate) { device in
            Button("仅用于本次检测") { test.select(device) }
            Button("取消", role: .cancel) {}
        } message: { device in
            Text("已通过开关手机蓝牙确认「" + (test.trial?.classicName ?? "") + "」对应「"
                 + PresenceMonitor.shared.displayName(device.id) + "」（" + String(device.id.prefix(8)) + "）？")
        }
        .confirmationDialog("重新检测会替换上一次结果", isPresented: $restart) {
            Button("重新检测") { start() }
            Button("取消", role: .cancel) {}
        }
        .fileExporter(isPresented: $exporting, document: report, contentType: .plainText,
                      defaultFilename: reportName) { result in
            switch result {
            case .success(let url): savedFile = url
            case .failure(let problem):
                if (problem as NSError).code != NSUserCancelledError { error = problem.localizedDescription }
            }
        }
    }

    @ViewBuilder private func live(_ trial: BroadcastTrial, now: TimeInterval) -> some View {
        let segment = trial.current
        if segment.phase == .discovery {
            Text("把手机放在 Mac 旁，点选要检测的设备。名称不确定时，可开关手机蓝牙，对照最近广播时间。")
                .foregroundStyle(Theme.ink2)
            classicNames(trial)
            Text("BLE 广播").font(Theme.text(11, .semibold)).foregroundStyle(Theme.ink2)
            let monitor = PresenceMonitor.shared
            let devices = monitor.allDevices().sorted { $0.id < $1.id }
            ScrollView {
                if devices.isEmpty {
                    Text("等待附近设备广播…").padding(.top, 32)
                }
                VStack(spacing: 2) {
                    ForEach(devices, id: \.id) { device in
                        Button {
                            if trial.classicName == nil { test.select(device) } else { candidate = device }
                        } label: {
                            HStack {
                                Text(monitor.displayName(device.id)).lineLimit(1)
                                Text(String(device.id.prefix(8))).font(Theme.mono(10)).foregroundStyle(Theme.ink3)
                                Spacer()
                                let age = max(0, Int(Date().timeIntervalSince(device.lastSeen)))
                                Text(age == 0 ? "刚收到" : "\(age) 秒前")
                                    .monospacedDigit().foregroundStyle(Theme.ink2)
                                Image(systemName: "chevron.right").foregroundStyle(Theme.ink3)
                            }
                            .padding(9)
                            .background(Theme.sheet2, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: 160)
        } else {
            Text(trial.displayName ?? "").font(Theme.text(13, .semibold)).lineLimit(2)
            if trial.usesClassic, let id = trial.targetID {
                let state = PresenceMonitor.shared.classicObservations[id]?.state(at: now) ?? .pending
                Text("经典蓝牙 · " + state.rawValue + " · 约每 30 秒查找一次")
                    .font(Theme.text(11)).foregroundStyle(Theme.ink2)
            }
            HStack {
                Text(segment.phase.rawValue)
                Spacer()
                Text(BroadcastTrial.seconds(segment.elapsed(at: now))).monospacedDigit()
            }
            .foregroundStyle(Theme.signal)
            Divider()
            switch segment.phase {
            case .awake:
                Text("亮屏基线已收到 \(segment.count) 次\(trial.sampleName)。按手机电源键息屏时，点下方按钮。")
                Button("手机已息屏") { test.mark(.screenOff) }
            case .screenOff:
                Text("最长连续未收到\(trial.sampleName)　" + BroadcastTrial.seconds(segment.longestSilence(at: now)))
                    .monospacedDigit()
                Text("手机留在桌边息屏静置，建议至少 5 分钟。拿起手机出发时点下方按钮。")
                    .foregroundStyle(Theme.ink2)
                Button("带手机离开") { test.mark(.away) }
            case .away:
                Text("离开阶段已连续 " + BroadcastTrial.seconds(now - (segment.last ?? segment.start)) + " 没收到\(trial.sampleName)。")
                    .monospacedDigit()
                Text("建议等到连续 60 秒没有\(trial.sampleName)，再带手机回来。回到桌边的那一刻点下方按钮。")
                    .foregroundStyle(Theme.ink2)
                Button("已回到桌边") { test.mark(.returned) }
            case .returned:
                if let first = segment.first {
                    Text("回桌后 " + BroadcastTrial.seconds(first - segment.start) + " 收到首个目标\(trial.sampleName)。")
                        .monospacedDigit()
                    Button("再测一次往返") { test.mark(.away) }
                } else {
                    Text("正在等待这台手机的新\(trial.sampleName)。若一直收不到，可直接结束并导出等待时长。")
                }
            case .discovery: EmptyView()
            }
        }
    }

    @ViewBuilder private func classicNames(_ trial: BroadcastTrial) -> some View {
        HStack {
            Button {
                selectedClassicAddress = nil
                test.useClassicName(nil)
                let monitor = PresenceMonitor.shared
                if monitor.identifyingNames { monitor.stopIdentifyingNames() }
                else { monitor.identifyNames() }
            } label: {
                Label(PresenceMonitor.shared.identifyingNames ? "停止识别" : "识别设备名称", systemImage: "magnifyingglass")
            }
            if !classic.devices.isEmpty {
                Picker("经典蓝牙设备", selection: Binding<String?>(
                    get: { selectedClassicAddress },
                    set: { address in
                        selectedClassicAddress = address
                        test.useClassicName(classic.devices.first { $0.id == address }?.name)
                    }
                )) {
                    Text("选择经典蓝牙设备").tag(nil as String?)
                    ForEach(classic.devices) { device in
                        Text(device.name + " · " + device.id.suffix(5)).tag(Optional(device.id))
                    }
                }
                .labelsHidden()
            }
        }
        if let address = selectedClassicAddress, let device = classic.devices.first(where: { $0.id == address }) {
            Button("用经典蓝牙检测 " + device.name) { test.selectClassic(device) }
            Text("也可以点下方已确认属于这台手机的 BLE 条目，单独测广播。")
                .foregroundStyle(Theme.ink2)
        } else if let status = PresenceMonitor.shared.nameSearchStatus ?? classic.status {
            Text(status).foregroundStyle(Theme.ink2)
        }
    }

    private func results(_ trial: BroadcastTrial) -> some View {
        ScrollView {
            Text(reportText(trial)).textSelection(.enabled)
                .font(Theme.text(12).monospacedDigit())
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 235)
    }

    private var reportName: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "NearbyPass-手机广播检测-" + formatter.string(from: test.trial?.started ?? Date())
    }

    private func reportText(_ trial: BroadcastTrial) -> String {
        trial.report(appVersion: Updater.currentVersion, system: ProcessInfo.processInfo.operatingSystemVersionString)
    }

    private func exportReport() {
        guard let trial = test.trial, !trial.isRunning else { return }
        error = nil
        report = BroadcastReport(reportText(trial))
        exporting = true
    }

    private func start() {
        selectedClassicAddress = nil
        error = test.start()
        if error == nil { savedFile = nil }
    }
}
