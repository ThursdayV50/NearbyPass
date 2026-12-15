// SettingsView.swift — Apple Liquid Glass 设置主界面
//
// 真正的液态玻璃架构：
//   · 撤掉整窗老式磨砂 NSVisualEffectView，改用带状态光斑的光学景深画布（LiquidCanvasBackdrop）
//   · 左侧：大圆角悬浮雷达岛（四边留空浮起），雷达光环穿过中央与上下 .clear.interactive() 液态玻璃控件
//   · 右侧：全高滚动设置卡片，直接从顶部与底部悬浮的 .clear.interactive() 液态玻璃胶囊后方穿行，
//     滚动时能直接看到卡片边缘与文字在玻璃内产生实时透镜折射

import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var m = AppModel.shared

    @State private var renameTarget: DeviceVM? = nil
    @State private var renameText = ""
    @State private var showPasswordSheet = false
    @State private var passwordInput = ""

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            deviceSection
            thresholdSection
            behaviorSection
            advancedSection
        }
        .padding(.horizontal, 20)
        .padding(.top, 58)    // 让首屏卡片落在悬浮顶栏下方，但滚动时可直接从玻璃胶囊背后穿行折射
        .padding(.bottom, 82) // 给悬浮液态玻璃底部 Dock 留出滚动余量
    }

    var body: some View {
        ZStack(alignment: .top) {
            LiquidCanvasBackdrop(presence: m.presenceState)
                .ignoresSafeArea()

            HStack(spacing: 0) {
                // 左侧：macOS Tahoe 风格大圆角悬浮雷达岛
                FieldPane()
                    .frame(width: 346)
                    .padding(.leading, 14)
                    .padding(.top, 58)
                    .padding(.bottom, 14)

                // 右侧：全高滚动区 + 底部悬浮 .clear.interactive() 液态玻璃 Dock
                ZStack(alignment: .bottom) {
                    ScrollView(.vertical, showsIndicators: false) {
                        content
                    }
                    .liquidScrollEdge()

                    floatingFooter
                }
            }

            // 顶部悬浮液态玻璃导航胶囊（无硬分隔线，右侧卡片滚动时直接穿过其下方）
            floatingHeader
        }
        .frame(minWidth: 830, minHeight: 550)
        .sheet(item: $renameTarget) { d in
            renameSheet(d)
        }
        .sheet(isPresented: $showPasswordSheet) { passwordSheet }
        .onAppear { m.start() }
    }

    // MARK: - 顶部悬浮通透液态玻璃胶囊（避开左上角交通灯）

    private var floatingHeader: some View {
        let host = HostModel.current
        return LiquidGlassContainer(spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: 8) {
                    HostDeviceIcon(size: 18, host: host)
                    Text("NearbyPass")
                        .font(Theme.text(13, .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("·")
                        .foregroundStyle(Theme.ink3)
                    Text(host.displayTitle)
                        .font(Theme.text(11.5, .medium))
                        .foregroundStyle(Theme.ink2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .liquidGlassCapsule(interactive: true, clear: true)

                Spacer(minLength: 10)

                if m.paused {
                    Text("已暂停")
                        .font(Theme.text(11.5, .semibold))
                        .foregroundStyle(Theme.caution)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6.5)
                        .liquidGlassCapsule(tint: Theme.caution.opacity(0.20), interactive: true, clear: true)
                }

                LiquidStatusPill(
                    text: pillText,
                    dot: m.presenceDot,
                    tint: statusTint
                )
            }
        }
        .padding(.leading, 80) // 留出 macOS 红黄绿按钮区域
        .padding(.trailing, 20)
        .padding(.top, 12)
    }

    private var statusTint: Color? {
        if m.bluetoothStatusText != nil { return Theme.away.opacity(0.16) }
        switch m.presenceState {
        case .present:  return Theme.present.opacity(0.14)
        case .deadzone: return Theme.caution.opacity(0.14)
        case .absent:   return Theme.away.opacity(0.12)
        case .unknown:  return nil
        }
    }

    private var pillText: String {
        if let status = m.bluetoothStatusText { return status }
        if let r = m.devices.first(where: { $0.primary })?.rssi ?? m.bestRSSI {
            return "\(m.presenceText) · \(r) dBm"
        }
        return m.presenceText
    }

    // MARK: - 设备

    private var deviceSection: some View {
        Section(title: "设备", note: trustedHint, grouped: false) {
            VStack(alignment: .leading, spacing: 8) {
                DeviceDiscoveryView(model: m) { device in
                    renameText = device.name
                    renameTarget = device
                }

                if m.primaryIsWeak {
                    warn("主设备不是随身设备，人离开时可能不会自动锁屏")
                }
            }
        }
    }

    private var trustedHint: String {
        let missing = m.trustedCount - m.devices.filter { $0.trusted }.count
        if missing > 0 { return "已勾选 \(m.trustedCount) 台 · \(missing) 台等待信号" }
        return "已勾选 \(m.trustedCount) 台"
    }

    // MARK: - 阈值

    private var thresholdSection: some View {
        Section(title: "强度阈值", note: "主设备信号") {
            VStack(alignment: .leading, spacing: 14) {
                thresholdVisualBar

                thresholdRow(
                    title: "解锁强度",
                    hint: "信号强于此值才允许自动解锁",
                    accent: Theme.signal,
                    value: Binding(get: { m.unlockThreshold },
                                   set: { v in m.setThresholds(low: m.lockThreshold, high: v) })
                )

                Rectangle().fill(Theme.hair2).frame(height: 0.75)

                thresholdRow(
                    title: "锁屏强度",
                    hint: "弱于此值即判定为离开",
                    accent: Theme.caution,
                    value: Binding(get: { m.lockThreshold },
                                   set: { v in m.setThresholds(low: v, high: m.unlockThreshold) })
                )

                Text("两个阈值之间是迟滞缓冲区，避免信号抖动导致反复锁屏与解锁。")
                    .font(Theme.text(10.5))
                    .foregroundStyle(Theme.ink3)
            }
        }
    }

    private var thresholdVisualBar: some View {
        GeometryReader { geo in
            let span = CGFloat(Settings.thresholdMax - Settings.thresholdMin)
            let lockFrac = CGFloat(m.lockThreshold - Settings.thresholdMin) / span
            let unlockFrac = CGFloat(m.unlockThreshold - Settings.thresholdMin) / span
            let w = geo.size.width

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(Theme.away.opacity(0.32))
                    .frame(width: max(4, w * lockFrac))
                Capsule()
                    .fill(Theme.signal.opacity(0.50))
                    .frame(width: max(4, w * (1 - unlockFrac)))
                    .offset(x: w * unlockFrac)

                if let live = m.devices.first(where: { $0.primary })?.rssi ?? m.bestRSSI {
                    let clamped = min(max(live, Settings.thresholdMin), Settings.thresholdMax)
                    let liveFrac = CGFloat(clamped - Settings.thresholdMin) / span
                    Circle()
                        .fill(m.presenceDot)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        .shadow(color: m.presenceDot.opacity(0.75), radius: 4)
                        .offset(x: max(0, min(w - 9, w * liveFrac - 4.5)))
                }
            }
        }
        .frame(height: 6.5)
    }

    private func thresholdRow(title: String, hint: String, accent: Color,
                              value: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title).font(Theme.text(12.5, .medium)).foregroundStyle(Theme.ink)
                    Text(hint).font(Theme.text(10.5)).foregroundStyle(Theme.ink3)
                }
                Spacer(minLength: 8)
                Text("\(value.wrappedValue) dBm")
                    .font(Theme.mono(11.5, .semibold))
                    .foregroundStyle(accent)
                    .monospacedDigit()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(accent.opacity(0.14), in: Capsule())
            }
            Slider(
                value: Binding(get: { Double(value.wrappedValue) },
                               set: { value.wrappedValue = Int($0.rounded()) }),
                in: -95 ... -40, step: 1)
                .controlSize(.small)
                .tint(accent)
        }
    }

    // MARK: - 行为

    private var behaviorSection: some View {
        Section(title: "自动化行为") {
            VStack(alignment: .leading, spacing: 12) {
                InkToggle(title: "授权弹窗出现时，确认后填入密码",
                          subtitle: "系统授权、触控 ID / 密码认证、「密码」App、系统设置与钥匙串解锁时自动填写",
                          isOn: Binding(get: { m.autoFill }, set: { m.setAutoFill($0) }))

                Rectangle().fill(Theme.hair2).frame(height: 0.75)

                InkToggle(title: "锁屏后自动解锁",
                          subtitle: "主设备在场且信号达到解锁强度时自动解锁",
                          isOn: Binding(get: { m.autoUnlock }, set: { m.setAutoUnlock($0) }))

                Rectangle().fill(Theme.hair2).frame(height: 0.75)

                InkToggle(title: "离开后自动锁屏",
                          subtitle: "信号持续弱于锁屏强度，达到延迟后自动锁屏（无设备手动解锁或键鼠活跃时自动保护）",
                          isOn: Binding(get: { m.autoLock }, set: { m.setAutoLock($0) }))

                if m.autoLock && m.manualUnlockProtected {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 10))
                        Text("当前为无设备手动解锁会话，已暂挂自动锁屏，待信任设备重新回到附近后自动恢复。")
                            .font(Theme.text(11))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Theme.signal)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        Theme.signal.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: OSCorners.current.inset, style: .continuous)
                    )
                }

                SubRow {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("离开判定延迟")
                                .font(Theme.text(11.5, .medium))
                                .foregroundStyle(Theme.ink2)
                            Spacer(minLength: 8)
                            Text("\(Int(m.delay)) 秒")
                                .font(Theme.mono(11, .semibold))
                                .foregroundStyle(Theme.ink)
                                .monospacedDigit()
                        }
                        Slider(value: Binding(get: { m.delay }, set: { m.setDelay($0) }),
                               in: 0 ... 300, step: 5)
                            .controlSize(.small)
                            .tint(Theme.signal)
                        Text(m.delay < 1
                             ? "0 秒：一越过锁屏环就锁，不等待。信号在阈值附近抖动时可能锁了又解。"
                             : "避免起身倒水、去拿快递等短暂离开就误锁屏。")
                            .font(Theme.text(10.5))
                            .foregroundStyle(Theme.ink3)
                    }
                }
                .opacity(m.autoLock ? 1 : 0.45)
                .allowsHitTesting(m.autoLock)

                Rectangle().fill(Theme.hair2).frame(height: 0.75)

                InkToggle(title: "登录时自动启动",
                          subtitle: "开机后静默驻留菜单栏，不弹窗口",
                          isOn: Binding(get: { m.launchAtLogin }, set: { m.setLaunchAtLogin($0) }))

                if let problem = m.loginItemProblem {
                    warn("登录项设置失败：\(problem)")
                } else if m.loginItemNeedsApproval {
                    warn("需要在「系统设置 › 通用 › 登录项」里允许 NearbyPass")
                }
            }
        }
    }

    private func warn(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
            Text(text).font(Theme.text(11))
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.caution)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            Theme.caution.opacity(0.12),
            in: RoundedRectangle(cornerRadius: OSCorners.current.inset, style: .continuous)
        )
    }

    // MARK: - 高级

    private var advancedSection: some View {
        Section(title: "偏好与诊断") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("弹窗冷却")
                        .font(Theme.text(12, .medium))
                        .foregroundStyle(Theme.ink2)
                        .frame(width: 60, alignment: .leading)
                    Slider(value: Binding(get: { m.cooldown }, set: { m.setCooldown($0) }),
                           in: 3 ... 120, step: 1)
                        .controlSize(.small)
                        .tint(Theme.signal)
                    Text("\(Int(m.cooldown)) 秒")
                        .font(Theme.mono(11, .medium))
                        .foregroundStyle(Theme.ink2)
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }

                Rectangle().fill(Theme.hair2).frame(height: 0.75)

                InkToggle(title: "在菜单栏显示图标",
                          subtitle: "隐藏后功能照常运行，重新打开 App 即可回到设置",
                          isOn: Binding(get: { m.showInMenuBar },
                                        set: { m.setShowInMenuBar($0) }))

                Rectangle().fill(Theme.hair2).frame(height: 0.75)

                HStack(spacing: 8) {
                    LiquidGlassContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                Diagnostics.export()
                            } label: {
                                Label("导出诊断日志", systemImage: "square.and.arrow.down")
                                    .font(Theme.text(11.5, .medium))
                            }
                            .controlSize(.small)
                            .liquidGlassButton()
                            .focusEffectDisabled()

                            Button {
                                Diagnostics.openNewIssue()
                            } label: {
                                Label("提 Issue", systemImage: "text.bubble")
                                    .font(Theme.text(11.5, .medium))
                            }
                            .controlSize(.small)
                            .liquidGlassButton()
                            .focusEffectDisabled()

                            Button {
                                TutorialWindow.shared.show()
                            } label: {
                                Label("使用教程", systemImage: "book.pages")
                                    .font(Theme.text(11.5, .medium))
                            }
                            .controlSize(.small)
                            .liquidGlassButton()
                            .focusEffectDisabled()
                        }
                    }
                    Spacer()
                }
                Text("导出会把系统信息、设备列表与脱敏日志写为 txt，提 Issue 时拖进输入框即可。")
                    .font(Theme.text(10.5))
                    .foregroundStyle(Theme.ink3)
            }
        }
    }

    // MARK: - 悬浮通透 .clear.interactive() 液态玻璃底部操作栏

    private static let githubRepoURL = URL(string: "https://github.com/ThursdayV50/NearbyPass")!

    private var floatingFooter: some View {
        LiquidGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    dockAction(
                        title: "检查更新",
                        symbol: "arrow.triangle.2.circlepath",
                        help: "检查新版本（当前 v\(Updater.currentVersion)）"
                    ) { Updater.shared.checkInteractive() }

                    dockDivider

                    dockAction(
                        title: m.hasPassword ? "修改密码" : "设置密码",
                        symbol: "key.fill",
                        highlight: !m.hasPassword ? Theme.signal : nil
                    ) { showPasswordSheet = true }

                    dockDivider

                    dockAction(
                        title: m.axTrusted ? "权限正常" : "去授权",
                        symbol: m.axTrusted ? "checkmark.shield.fill" : "exclamationmark.shield",
                        highlight: !m.axTrusted ? Theme.caution : nil
                    ) { Dialogs.permissionCheck() }

                    dockDivider

                    dockAction(
                        title: "去点赞",
                        symbol: "star.fill",
                        symbolColor: Theme.star,
                        help: "打开 GitHub 项目主页给 NearbyPass 点 Star"
                    ) { NSWorkspace.shared.open(Self.githubRepoURL) }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .liquidGlassCapsule(interactive: true, clear: true)

                Spacer(minLength: 4)

                Button { m.setPaused(!m.paused) } label: {
                    Label(m.paused ? "恢复运行" : "暂停",
                          systemImage: m.paused ? "play.fill" : "pause.fill")
                        .font(Theme.text(11.5, .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
                .buttonStyle(TactilePressButtonStyle())
                .focusEffectDisabled()
                .foregroundStyle(m.paused ? Theme.caution : Theme.ink)
                .liquidGlassCapsule(
                    tint: m.paused ? Theme.caution.opacity(0.24) : nil,
                    interactive: true,
                    clear: true
                )
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 14)
    }

    private var dockDivider: some View {
        Rectangle()
            .fill(Theme.hair)
            .frame(width: 0.75, height: 14)
    }

    private func dockAction(
        title: String,
        symbol: String,
        highlight: Color? = nil,
        symbolColor: Color? = nil,
        help: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        DockBarButton(
            title: title,
            symbol: symbol,
            highlight: highlight,
            symbolColor: symbolColor,
            helpText: help,
            action: action
        )
    }

    // MARK: - 弹层

    private func renameSheet(_ d: DeviceVM) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重命名设备")
                .font(Theme.text(15, .semibold))
            Text(d.id)
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
            TextField("例如 我的手机", text: $renameText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                LiquidGlassContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("取消") { renameTarget = nil }
                            .liquidGlassButton()
                        Button("保存") {
                            m.rename(d.id, to: renameText)
                            renameTarget = nil
                        }
                        .liquidGlassButton(prominent: true)
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 360)
    }

    private var passwordSheet: some View {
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
                        Button("取消") { passwordInput = ""; showPasswordSheet = false }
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

    private func savePassword() {
        guard !passwordInput.isEmpty else { return }
        if KeychainStore.shared.save(passwordInput) {
            Log.shared.registerSecret(passwordInput)
            Log.info("密码已保存")
            Notifier.post(title: "NearbyPass", body: "密码已保存")
            m.refresh()
        } else {
            Log.error("密码保存失败")
            Dialogs.info("密码保存失败", "系统钥匙串没有接受写入。请检查钥匙串访问权限后重试。")
        }
        passwordInput = ""
        showPasswordSheet = false
    }
}

private struct TactilePressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

private struct DockBarButton: View {
    let title: String
    let symbol: String
    var highlight: Color? = nil
    var symbolColor: Color? = nil
    var helpText: String? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(symbolColor ?? highlight ?? Theme.ink)
                Text(title)
                    .font(Theme.text(11.5, highlight != nil ? .semibold : .medium))
                    .foregroundStyle(highlight ?? Theme.ink)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(hovered ? Color.primary.opacity(0.09) : Color.clear, in: Capsule())
            .animation(.easeOut(duration: 0.12), value: hovered)
            .contentShape(Capsule())
        }
        .buttonStyle(TactilePressButtonStyle())
        .focusEffectDisabled()
        .help(helpText ?? title)
        .onHover { hovered = $0 }
    }
}
