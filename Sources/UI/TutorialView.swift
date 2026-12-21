// TutorialView.swift — 首次启动的 5 步交互式引导（中性 Apple Liquid Glass 风格）
//
// 不只是"讲一遍"，而是带着把该设的东西直接设完：选主设备、调两个阈值、配钥匙串密码与权限。
// 每一步都是真实可交互的，配置完成即可直接进入日常使用。

import SwiftUI
import AppKit

enum Motion {
    static var reduced: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.84)
    static let quick = Animation.spring(response: 0.28, dampingFraction: 0.86)
}

struct TutorialView: View {
    @State private var page = TutorialView.initialPage
    @ObservedObject private var m = AppModel.shared

    /// 调试用：`--tut-page=2` 直接停在某一页，方便检查。
    private static var initialPage: Int {
        for a in CommandLine.arguments where a.hasPrefix("--tut-page=") {
            if let n = Int(a.dropFirst("--tut-page=".count)) { return max(0, min(4, n)) }
        }
        return 0
    }
    var onDone: () -> Void

    private let titles = ["距离场", "选设备", "调强度", "开权限", "启动方式"]

    var body: some View {
        ZStack(alignment: .top) {
            LiquidCanvasBackdrop(presence: m.presenceState)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                ZStack {
                    switch page {
                    case 0: DemoPage()
                    case 1: DevicePage()
                    case 2: ThresholdPage()
                    case 3: PermissionPage()
                    default: LaunchPage()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .animation(Motion.reduced ? .easeInOut(duration: 0.18) : Motion.spring, value: page)

                bottomBar
            }
        }
        .frame(width: 740, height: 540)
        .onAppear { m.start() }
    }

    // MARK: - 顶部悬浮液态玻璃胶囊（避开左上角交通灯）

    private var topBar: some View {
        let host = HostModel.current
        return LiquidGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    HostDeviceIcon(size: 16, host: host)
                    Text("NearbyPass")
                        .font(Theme.text(12.5, .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("·")
                        .foregroundStyle(Theme.ink3)
                    Text(titles[min(page, titles.count - 1)])
                        .font(Theme.text(12, .medium))
                        .foregroundStyle(Theme.ink2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .liquidGlassCapsule(interactive: true, clear: true)

                Spacer(minLength: 10)

                HStack(spacing: 6) {
                    ForEach(0 ..< titles.count, id: \.self) { i in
                        Button {
                            page = i
                        } label: {
                            Capsule()
                                .fill(i == page ? Theme.signal : Color.primary.opacity(0.22))
                                .frame(width: i == page ? 20 : 6.5, height: 6.5)
                                .animation(Motion.quick, value: page)
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .help(titles[i])
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8.5)
                .liquidGlassCapsule(interactive: false, clear: true)

                Button("跳过") { onDone() }
                    .controlSize(.small)
                    .liquidGlassButton()
                    .focusEffectDisabled()
            }
        }
        .padding(.leading, 80)
        .padding(.trailing, 20)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    // MARK: - 底部悬浮液态玻璃操作栏

    private var bottomBar: some View {
        LiquidGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                if page > 0 {
                    Button("上一步") { page -= 1 }
                        .controlSize(.regular)
                        .liquidGlassButton()
                        .focusEffectDisabled()
                } else {
                    Text("步骤 1 / \(titles.count)")
                        .font(Theme.mono(11, .medium))
                        .foregroundStyle(Theme.ink3)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .liquidGlassCapsule(interactive: false, clear: true)
                }

                Spacer()

                if page > 0 {
                    Text("步骤 \(page + 1) / \(titles.count)")
                        .font(Theme.mono(11, .medium))
                        .foregroundStyle(Theme.ink3)
                }

                Spacer()

                Button(page == titles.count - 1 ? "开始使用" : "下一步") {
                    if page == titles.count - 1 {
                        onDone()
                    } else {
                        page += 1
                    }
                }
                .controlSize(.regular)
                .liquidGlassButton(prominent: true)
                .focusEffectDisabled()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }
}

// MARK: - 01 距离场

private struct DemoPage: View {
    @ObservedObject private var m = AppModel.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var rssi: Int? = -58
    @State private var caption = "手机在口袋里，它知道你在"
    @State private var detail = "信号强过解锁环，屏幕上不会上锁"
    @State private var task: Task<Void, Never>?

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OSCorners.current.card, style: .continuous)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            // 左侧同心圆角雷达岛（与设置主界面一致）
            ZStack(alignment: .top) {
                DistanceField(
                    rssi: rssi,
                    unlock: -62,
                    lock: -84,
                    deviceName: m.primaryName.isEmpty ? nil : m.primaryName,
                    present: (rssi ?? -95) >= -84,
                    placeholderName: m.primaryName.isEmpty
                )
                .padding(.top, 26)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

                HStack {
                    Text("距离场演示")
                        .font(Theme.text(11, .semibold))
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .liquidGlassCapsule(interactive: false, clear: true)
                    Spacer()
                    if let rssi {
                        Text("\(rssi) dBm")
                            .font(Theme.mono(11, .semibold))
                            .foregroundStyle(Theme.ink)
                            .monospacedDigit()
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .liquidGlassCapsule(interactive: false, clear: true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
            }
            .frame(width: 318, height: 382)
            .concentricSurface(
                minimum: OSCorners.current.island,
                fallbackRadius: OSCorners.current.island,
                fill: Theme.cardFill(colorScheme),
                border: Theme.cardBorder(colorScheme),
                lineWidth: 1,
                shadowColor: .black.opacity(colorScheme == .dark ? 0.22 : 0.055),
                shadowRadius: 14,
                shadowY: 4
            )

            // 右侧说明与图例卡片
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("它现在知道你在不在")
                        .font(Theme.text(17, .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(caption)
                        .font(Theme.text(12.5, .medium))
                        .foregroundStyle(Theme.signal)
                    Text(detail)
                        .font(Theme.text(11.5))
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 36, alignment: .topLeading)
                }

                VStack(alignment: .leading, spacing: 9) {
                    legend(Theme.signal, "解锁环", "信号强于此值才允许自动解锁")
                    Rectangle().fill(Theme.hair2).frame(height: 0.75)
                    legend(Theme.caution, "锁屏环", "弱于此值开始计时，延迟后自动锁屏")
                    Rectangle().fill(Theme.hair2).frame(height: 0.75)
                    legend(Theme.ink3, "两环之间（迟滞带）", "保持当前状态不变，避免在边界反复抖动")
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.cardFill(colorScheme), in: cardShape)
                .overlay(cardShape.strokeBorder(Theme.cardBorder(colorScheme), lineWidth: 0.9))

                Button {
                    run()
                } label: {
                    Label("重播演示", systemImage: "arrow.counterclockwise")
                        .font(Theme.text(11.5, .medium))
                }
                .controlSize(.small)
                .liquidGlassButton()
                .focusEffectDisabled()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { run() }
        .onDisappear { task?.cancel() }
    }

    private func legend(_ c: Color, _ title: String, _ note: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(c)
                .frame(width: 7, height: 7)
                .padding(.top, 4.5)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(Theme.text(11.5, .semibold))
                    .foregroundStyle(Theme.ink)
                Text(note)
                    .font(Theme.text(10.5))
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func run() {
        task?.cancel()
        task = Task { @MainActor in
            while !Task.isCancelled {
                rssi = -58
                caption = "手机在口袋里，它知道你在"
                detail = "信号强过解锁环，屏幕上不会上锁"
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                guard !Task.isCancelled else { return }

                rssi = -74
                caption = "你起身走开了"
                detail = "信号落进两个环之间：不锁屏也不解锁，避免边界误判"
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                guard !Task.isCancelled else { return }

                rssi = -88
                caption = "越过锁屏环"
                detail = "开始倒数离开延迟（默认 45 秒），中途信号回来自动取消"
                try? await Task.sleep(nanoseconds: 1_700_000_000)
                guard !Task.isCancelled else { return }

                rssi = -93
                caption = "屏幕锁上了"
                detail = "之后只要你带主设备回到桌前，就会自动填密码解锁"
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }

                rssi = -76
                caption = "你回来了"
                detail = "进入缓冲带，继续靠近就会越过解锁环"
                try? await Task.sleep(nanoseconds: 1_300_000_000)
                guard !Task.isCancelled else { return }

                rssi = -56
                caption = "越过解锁环，自动解锁"
                detail = "不需要确认，也不需要手动敲密码"
                try? await Task.sleep(nanoseconds: 1_800_000_000)
            }
        }
    }
}

// MARK: - 02 选设备

private struct DevicePage: View {
    @ObservedObject private var m = AppModel.shared
    @Environment(\.colorScheme) private var colorScheme

    private var hasPrimary: Bool { !m.primaryName.isEmpty }
    private var pillShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OSCorners.current.inset, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            head(
                "挑一台随身设备",
                "勾选设备用于在场判断，点星标设为解锁主设备；安卓手机先在「系统设置 › 蓝牙」配对后会自动出现在列表中。"
            )

            DeviceDiscoveryView(model: m, visibleRows: 4)

            HStack(spacing: 8) {
                Image(systemName: hasPrimary ? "star.fill" : "star")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(hasPrimary ? Theme.star : Theme.ink3)
                Text(hasPrimary ? "解锁主设备 · \(m.primaryName)" : "点设备右侧的星标设为解锁主设备")
                    .font(Theme.text(11.5, hasPrimary ? .medium : .regular))
                    .foregroundStyle(hasPrimary ? Theme.ink : Theme.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if m.trustedCount > 0 {
                    Text("已勾选 \(m.trustedCount) 台")
                        .font(Theme.text(11).monospacedDigit())
                        .foregroundStyle(Theme.ink3)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.cardFill(colorScheme), in: pillShape)
            .overlay(pillShape.strokeBorder(Theme.cardBorder(colorScheme), lineWidth: 0.85))
        }
        .padding(.horizontal, 22)
    }
}

// MARK: - 03 调强度

private struct ThresholdPage: View {
    @ObservedObject private var m = AppModel.shared
    @Environment(\.colorScheme) private var colorScheme

    private var liveOrDemoRSSI: Int {
        m.devices.first(where: { $0.primary })?.rssi ?? m.bestRSSI ?? -72
    }

    private var hasLiveSignal: Bool {
        (m.devices.first(where: { $0.primary })?.rssi ?? m.bestRSSI) != nil
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OSCorners.current.card, style: .continuous)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            ZStack(alignment: .top) {
                DistanceField(
                    rssi: liveOrDemoRSSI,
                    unlock: m.unlockThreshold,
                    lock: m.lockThreshold,
                    deviceName: m.primaryName.isEmpty ? nil : m.primaryName,
                    present: liveOrDemoRSSI >= m.lockThreshold,
                    placeholderName: m.primaryName.isEmpty
                )
                .padding(.top, 26)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

                HStack {
                    Text(hasLiveSignal ? "实时信号" : "模拟信号")
                        .font(Theme.text(11, .semibold))
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .liquidGlassCapsule(interactive: false, clear: true)
                    Spacer()
                    Text("\(liveOrDemoRSSI) dBm")
                        .font(Theme.mono(11, .semibold))
                        .foregroundStyle(Theme.ink)
                        .monospacedDigit()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .liquidGlassCapsule(interactive: false, clear: true)
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
            }
            .frame(width: 310, height: 382)
            .concentricSurface(
                minimum: OSCorners.current.island,
                fallbackRadius: OSCorners.current.island,
                fill: Theme.cardFill(colorScheme),
                border: Theme.cardBorder(colorScheme),
                lineWidth: 1,
                shadowColor: .black.opacity(colorScheme == .dark ? 0.22 : 0.055),
                shadowRadius: 14,
                shadowY: 4
            )

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("把两个环放到合适的位置")
                        .font(Theme.text(16, .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("解锁环越贴近你平时的信号强度，回桌解锁越快；两环拉得越开，越不容易在边界抖动。")
                        .font(Theme.text(11.5))
                        .foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 12) {
                    slider(
                        "解锁强度",
                        "强于此值才允许自动解锁",
                        accent: Theme.signal,
                        value: Binding(
                            get: { m.unlockThreshold },
                            set: { m.setThresholds(low: m.lockThreshold, high: $0) }
                        )
                    )

                    Rectangle().fill(Theme.hair2).frame(height: 0.75)

                    slider(
                        "锁屏强度",
                        "弱于此值即判定为离开",
                        accent: Theme.caution,
                        value: Binding(
                            get: { m.lockThreshold },
                            set: { m.setThresholds(low: $0, high: m.unlockThreshold) }
                        )
                    )

                    Rectangle().fill(Theme.hair2).frame(height: 0.75)

                    HStack(alignment: .firstTextBaseline) {
                        Text("迟滞缓冲区")
                            .font(Theme.text(11, .medium))
                            .foregroundStyle(Theme.ink2)
                        Spacer()
                        Text("\(abs(m.unlockThreshold - m.lockThreshold)) dB")
                            .font(Theme.mono(12, .semibold))
                            .foregroundStyle(Theme.ink)
                            .monospacedDigit()
                    }
                }
                .padding(14)
                .background(Theme.cardFill(colorScheme), in: cardShape)
                .overlay(cardShape.strokeBorder(Theme.cardBorder(colorScheme), lineWidth: 0.9))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func slider(_ title: String, _ hint: String, accent: Color, value: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.text(12, .medium)).foregroundStyle(Theme.ink)
                    Text(hint).font(Theme.text(10)).foregroundStyle(Theme.ink3)
                }
                Spacer(minLength: 8)
                Text("\(value.wrappedValue) dBm")
                    .font(Theme.mono(11, .semibold))
                    .foregroundStyle(accent)
                    .monospacedDigit()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(accent.opacity(0.14), in: Capsule())
            }
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Int($0.rounded()) }
                ),
                in: -95 ... -40,
                step: 1
            )
            .controlSize(.small)
            .tint(accent)
        }
    }
}

// MARK: - 04 权限与钥匙串密码

private struct PermissionPage: View {
    @ObservedObject private var m = AppModel.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var showPasswordSheet = false
    @State private var passwordInput = ""

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OSCorners.current.card, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            head(
                "四项准备检查",
                "前两项决定能否感知设备与读取系统窗口；登录密码将加密保存在 macOS 登录钥匙串中。"
            )

            VStack(spacing: 0) {
                item(
                    m.axTrusted,
                    "辅助功能",
                    "读取系统授权弹窗与锁屏密码框并自动提交",
                    m.axTrusted ? nil : "去授权"
                ) {
                    AX.promptTrust()
                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(u)
                    }
                }
                divider
                item(
                    m.bluetoothOn,
                    "蓝牙",
                    "持续采样 BLE 广播与已配对设备的信号强度",
                    m.bluetoothOn ? nil : "打开设置"
                ) {
                    if let u = URL(string: "x-apple.systempreferences:com.apple.Bluetooth") {
                        NSWorkspace.shared.open(u)
                    }
                }
                divider
                item(
                    m.hasPassword,
                    "登录密码（登录钥匙串）",
                    "仅本机 NearbyPass 可读，不随 iCloud 同步，只用于自动填密与解锁",
                    m.hasPassword ? "修改密码" : "设置密码"
                ) {
                    showPasswordSheet = true
                }
                divider
                item(
                    m.axTrusted && m.hasPassword,
                    "锁屏界面可读",
                    "锁屏时由 loginwindow 显示密码框，同样依赖辅助功能与已保存密码",
                    nil
                ) {}
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Theme.cardFill(colorScheme), in: cardShape)
            .overlay(cardShape.strokeBorder(Theme.cardBorder(colorScheme), lineWidth: 0.9))

            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink3)
                    .padding(.top, 1.5)
                Text("在「系统设置 › 隐私与安全性 › 辅助功能」勾选 NearbyPass；若系统弹出钥匙串访问提示，选择「始终允许」即可在锁屏时无人值守解锁。")
                    .font(Theme.text(10.5))
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 22)
        .sheet(isPresented: $showPasswordSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("设置登录密码")
                    .font(Theme.text(15, .semibold))
                Text("存进 macOS 登录钥匙串，只有 NearbyPass 能读，不随 iCloud 同步；仅用于自动填授权弹窗与锁屏自动解锁。")
                    .font(Theme.text(11.5))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                SecureField("登录密码", text: $passwordInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { savePassword() }
                HStack {
                    Spacer()
                    LiquidGlassContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button("取消") {
                                passwordInput = ""
                                showPasswordSheet = false
                            }
                            .liquidGlassButton()
                            Button("保存") { savePassword() }
                                .liquidGlassButton(prominent: true)
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                }
            }
            .padding(22)
            .frame(width: 390)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.hair2)
            .frame(height: 0.75)
            .padding(.leading, 26)
    }

    private func item(
        _ ok: Bool,
        _ title: String,
        _ note: String,
        _ action: String?,
        _ run: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(ok ? Theme.present : Theme.ink3.opacity(0.55))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.text(12, .medium))
                    .foregroundStyle(Theme.ink)
                Text(note)
                    .font(Theme.text(10.5))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(2)
            }
            Spacer(minLength: 10)
            if let action {
                Button(action) { run() }
                    .controlSize(.small)
                    .liquidGlassButton()
                    .focusEffectDisabled()
            }
        }
        .padding(.vertical, 9)
    }

    private func savePassword() {
        guard !passwordInput.isEmpty else { return }
        if KeychainStore.shared.save(passwordInput) {
            Log.shared.registerSecret(passwordInput)
            Log.info("密码已保存（教程引导）")
            Notifier.post(title: "NearbyPass", body: "密码已保存到登录钥匙串")
            m.refresh()
        } else {
            Log.error("密码保存失败（教程引导）")
            Dialogs.info("密码保存失败", "系统钥匙串没有接受写入。请检查钥匙串访问权限后重试。")
        }
        passwordInput = ""
        showPasswordSheet = false
    }
}

// MARK: - 05 启动方式

private struct LaunchPage: View {
    @ObservedObject private var m = AppModel.shared
    @Environment(\.colorScheme) private var colorScheme

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OSCorners.current.card, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            head(
                "登录时自动启动",
                "开启后开机即静默驻留顶部菜单栏，不占程序坞，也不弹出窗口。"
            )

            VStack(alignment: .leading, spacing: 10) {
                InkToggle(
                    title: "登录时启动 NearbyPass",
                    subtitle: "开机后自动在后台监听附近信任设备",
                    isOn: Binding(
                        get: { m.launchAtLogin },
                        set: { m.setLaunchAtLogin($0) }
                    )
                )

                if let p = m.loginItemProblem {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                        Text("设置失败：\(p)").font(Theme.text(11))
                    }
                    .foregroundStyle(Theme.away)
                }
            }
            .padding(14)
            .background(Theme.cardFill(colorScheme), in: cardShape)
            .overlay(cardShape.strokeBorder(Theme.cardBorder(colorScheme), lineWidth: 0.9))

            VStack(alignment: .leading, spacing: 10) {
                Text("之后它会这样工作")
                    .font(Theme.text(12, .semibold))
                    .foregroundStyle(Theme.ink)

                VStack(alignment: .leading, spacing: 8) {
                    workRow("key.viewfinder", "授权弹窗", "系统认证框或「密码」App 锁定时先轻确认，点允许后自动填入密码")
                    workRow("lock.open.fill", "锁屏解锁", "先判断锁屏原因：空闲或离开锁屏自动解锁，你主动锁的不会被解开")
                    workRow("lock.shield", "离开锁屏", "越过锁屏环后按设定延迟倒计时，中途走回桌前自动取消")
                    workRow("menubar.rectangle", "菜单栏控制", "随时在顶部菜单栏查看信号强度、一键暂停或重新打开设置与教程")
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cardFill(colorScheme), in: cardShape)
            .overlay(cardShape.strokeBorder(Theme.cardBorder(colorScheme), lineWidth: 0.9))

            Spacer(minLength: 0)

            Text("点「开始使用」会进入设置主界面；之后随时可以从顶部菜单栏重看本教程。")
                .font(Theme.text(10.5))
                .foregroundStyle(Theme.ink3)
                .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22)
    }

    private func workRow(_ symbol: String, _ title: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.signal)
                .frame(width: 18, alignment: .center)
                .padding(.top, 1.5)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(Theme.text(11.5, .semibold))
                    .foregroundStyle(Theme.ink)
                Text(desc)
                    .font(Theme.text(10.5))
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 共用标题

private func head(_ title: String, _ note: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(title)
            .font(Theme.text(16, .semibold))
            .foregroundStyle(Theme.ink)
        Text(note)
            .font(Theme.text(11.5))
            .foregroundStyle(Theme.ink3)
            .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.top, 10)
    .padding(.bottom, 2)
}
