// SettingsView.swift — Apple Liquid Glass 三分区主界面
//
// 布局结构（左侧常驻光学雷达 + 顶部三页签液态玻璃导航 + 右侧专注卡片，零底部杂项 Dock）：
//   · 左侧：大圆角悬浮雷达岛（FieldPane），实时呈现主设备距离场、解锁/锁屏双环与遥测状态
//   · 顶部：统一液态玻璃工具栏（左侧机型徽章 · 中央 3 页签「设备 / 自动化 / 通用」· 右侧实时状态与暂停）
//   · 右侧：按心智模型清晰分区的单屏卡片，每个功能只有一个自然入口，聚焦蓝牙解锁、离开锁屏与授权填密三大核心

import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var m = AppModel.shared
    @StateObject private var tipController = HoverTipController()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabNamespace

    @State private var renameTarget: DeviceVM? = nil
    @State private var renameText = ""
    @State private var showPasswordSheet = false
    @State private var passwordInput = ""

    private static let githubRepoURL = URL(string: "https://github.com/ThursdayV50/NearbyPass")!
    private static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!

    var body: some View {
        ZStack(alignment: .top) {
            LiquidCanvasBackdrop(presence: m.presenceState)
                .ignoresSafeArea()

            HStack(spacing: 0) {
                // 左侧：常驻 macOS Tahoe 风格大圆角悬浮雷达岛
                FieldPane()
                    .frame(width: 330)
                    .padding(.leading, 14)
                    .padding(.top, 58)
                    .padding(.bottom, 14)

                // 右侧：按页签隔离的干净工作区
                ZStack(alignment: .top) {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            setupPrerequisiteBanner
                            activeTabContent
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 2)
                        .padding(.bottom, 24)
                    }
                    .liquidScrollEdge()

                    HoverTipOverlay(controller: tipController)
                }
                .coordinateSpace(name: "settingsRightPane")
                .environment(\.hoverTipController, tipController)
                .padding(.top, 54)
            }

            // 顶部统一悬浮液态玻璃导航栏（避开左上角交通灯）
            floatingHeader
        }
        .frame(minWidth: 830, minHeight: 540)
        .sheet(item: $renameTarget) { d in
            renameSheet(d)
        }
        .sheet(isPresented: $showPasswordSheet) { passwordSheet }
        .onAppear { m.start() }
        .onDisappear { tipController.clear() }
        .onChange(of: m.selectedTab) { _, _ in
            tipController.clear()
        }
    }

    // MARK: - 顶部统一悬浮液态玻璃工具栏

    private var floatingHeader: some View {
        let host = HostModel.current
        return LiquidGlassContainer(spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                // 左侧：品牌与本机机型胶囊
                HStack(spacing: 7) {
                    HostDeviceIcon(size: 16, host: host)
                    Text("NearbyPass")
                        .font(Theme.text(12.5, .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("·")
                        .foregroundStyle(Theme.ink3)
                    Text(host.displayTitle)
                        .font(Theme.text(11, .medium))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .liquidGlassCapsule(interactive: false, clear: true)

                Spacer(minLength: 8)

                // 中央：三分区液态玻璃导航胶囊（支持 ⌘1~⌘3）
                navigationTabs

                Spacer(minLength: 8)

                // 右侧：实时在场状态 + 一键暂停/恢复
                if m.paused {
                    Button { m.setPaused(false) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("已暂停 · 恢复")
                                .font(Theme.text(11.5, .semibold))
                        }
                        .foregroundStyle(Theme.caution)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .focusEffectDisabled()
                    .liquidGlassCapsule(tint: Theme.caution.opacity(0.22), interactive: true, clear: true)
                    .help("点击恢复自动填密、解锁与锁屏")
                } else {
                    HStack(spacing: 6) {
                        LiquidStatusPill(
                            text: pillText,
                            dot: m.presenceDot,
                            tint: statusTint
                        )

                        Button { m.setPaused(true) } label: {
                            Image(systemName: "pause.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.ink2)
                                .frame(width: 27, height: 27)
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .focusEffectDisabled()
                        .liquidGlassCircle(interactive: true, clear: true)
                        .help("暂停全部自动化功能")
                    }
                }
            }
        }
        .padding(.leading, 78) // 留出 macOS 红黄绿交通灯区域
        .padding(.trailing, 18)
        .padding(.top, 11)
    }

    private var navigationTabs: some View {
        HStack(spacing: 2) {
            ForEach(SettingsTab.allCases) { tab in
                TopNavTabButton(
                    tab: tab,
                    selected: m.selectedTab == tab,
                    showWarningDot: tab == .general && (!m.axTrusted || m.keychainBlocked),
                    namespace: tabNamespace
                ) {
                    if reduceMotion {
                        m.selectedTab = tab
                    } else {
                        withAnimation(.spring(duration: 0.28, bounce: 0.12)) {
                            m.selectedTab = tab
                        }
                    }
                }
            }
        }
        .padding(3)
        .liquidGlassCapsule(interactive: false, clear: true)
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

    // MARK: - 前置条件「还差一步」引导（全部就绪后零占位）

    @ViewBuilder
    private var setupPrerequisiteBanner: some View {
        let missingAX = !m.axTrusted
        let missingPW = !m.hasPassword
        let blockedKC = m.keychainBlocked
        let missingPrimary = m.trustedCount > 0 && m.primaryName.isEmpty

        if missingAX || missingPW || blockedKC || missingPrimary {
            VStack(alignment: .leading, spacing: 7) {
                if missingAX {
                    prerequisiteRow(
                        icon: "exclamationmark.shield.fill",
                        tint: Theme.caution,
                        text: "未授予「辅助功能」权限，自动填密、解锁与锁屏暂无法工作",
                        actionTitle: "去授权"
                    ) { openAccessibilitySettings() }
                }
                if blockedKC {
                    prerequisiteRow(
                        icon: "key.slash.fill",
                        tint: Theme.caution,
                        text: "登录钥匙串尚未放行密码读取，请点右侧按钮并在弹窗选「始终允许」",
                        actionTitle: "允许钥匙串"
                    ) { m.retryKeychainAccess() }
                } else if missingPW {
                    prerequisiteRow(
                        icon: "key.fill",
                        tint: Theme.signal,
                        text: "尚未设置开机登录密码，自动填密与锁屏解锁暂不会触发",
                        actionTitle: "设置密码"
                    ) { showPasswordSheet = true }
                }
                if missingPrimary {
                    prerequisiteRow(
                        icon: "star.slash",
                        tint: Theme.caution,
                        text: "尚未指定 ★ 解锁主设备，请在「设备」列表点亮一台随身设备的星标",
                        actionTitle: m.selectedTab == .devices ? nil : "去指定"
                    ) {
                        m.selectedTab = .devices
                    }
                }
            }
            .padding(.top, 12)
        }
    }

    private func prerequisiteRow(
        icon: String,
        tint: Color,
        text: String,
        actionTitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(Theme.text(11, .medium))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .controlSize(.small)
                    .liquidGlassButton(prominent: tint == Theme.signal, tint: tint)
                    .focusEffectDisabled()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
        .background(
            tint.opacity(0.12),
            in: RoundedRectangle(cornerRadius: OSCorners.current.inset, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: OSCorners.current.inset, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 0.8)
        }
    }

    // MARK: - 当前页签内容切换

    @ViewBuilder
    private var activeTabContent: some View {
        switch m.selectedTab {
        case .devices:
            devicesTab
        case .automation:
            automationTab
        case .general:
            generalTab
        }
    }

    // MARK: - 页签 1：设备与距离

    private var devicesTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            Section(title: "信任设备", note: trustedHint, grouped: false) {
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

            Section(title: "强度阈值", note: "★ 主设备") {
                VStack(alignment: .leading, spacing: 12) {
                    thresholdVisualBar
                        .hoverTip("蓝区为解锁强度，红区为锁屏强度，中间灰区为迟滞缓冲带（防信号抖动反复锁屏解锁）。解锁看 ★ 主设备，锁屏看全部已勾选设备。")

                    thresholdRow(
                        title: "解锁强度",
                        tip: "主设备信号强于此值才允许自动解锁",
                        accent: Theme.signal,
                        value: Binding(get: { m.unlockThreshold },
                                       set: { v in m.setThresholds(low: m.lockThreshold, high: v) })
                    )

                    Rectangle().fill(Theme.hair2).frame(height: 0.75)

                    thresholdRow(
                        title: "锁屏强度",
                        tip: "所有已勾选设备均弱于此值即判定为离开",
                        accent: Theme.caution,
                        value: Binding(get: { m.lockThreshold },
                                       set: { v in m.setThresholds(low: v, high: m.unlockThreshold) })
                    )
                }
            }
        }
    }

    private var trustedHint: String {
        let missing = m.trustedCount - m.devices.filter { $0.trusted }.count
        if missing > 0 { return "已勾选 \(m.trustedCount) 台 · \(missing) 台等待信号" }
        return "已勾选 \(m.trustedCount) 台"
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

    private func thresholdRow(title: String, tip: String, accent: Color,
                              value: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 5) {
                Text(title)
                    .font(Theme.text(12.5, .medium))
                    .foregroundStyle(Theme.ink)
                Image(systemName: "info.circle")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.ink4)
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
        .contentShape(Rectangle())
        .hoverTip(tip)
    }

    // MARK: - 页签 2：自动化（每个主开关与专属参数成对归位）

    private var automationTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. 授权弹窗自动填密 + 弹窗冷却
            Section(title: "弹窗填密") {
                VStack(alignment: .leading, spacing: 10) {
                    InkToggle(title: "授权弹窗自动填密",
                              tip: "系统授权、触控 ID / 密码认证、「密码」App、系统设置与钥匙串弹窗出现时，经你按 Return 确认后自动填入密码",
                              isOn: Binding(get: { m.autoFill }, set: { m.setAutoFill($0) }))

                    SubRow {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text("弹窗冷却")
                                    .font(Theme.text(11.5, .medium))
                                    .foregroundStyle(Theme.ink2)
                                Image(systemName: "info.circle")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Theme.ink4)
                                Spacer(minLength: 8)
                                Text("\(Int(m.cooldown)) 秒")
                                    .font(Theme.mono(11, .semibold))
                                    .foregroundStyle(Theme.ink)
                                    .monospacedDigit()
                            }
                            Slider(value: Binding(get: { m.cooldown }, set: { m.setCooldown($0) }),
                                   in: 3 ... 120, step: 1)
                                .controlSize(.small)
                                .tint(Theme.signal)
                        }
                        .contentShape(Rectangle())
                        .hoverTip("自动填密失败或手动取消后，在这段时间内不再重复弹出确认浮窗")
                    }
                    .opacity(m.autoFill ? 1 : 0.45)
                    .allowsHitTesting(m.autoFill)
                }
            }

            // 2. 锁屏后自动解锁 + 息屏不唤醒
            Section(title: "靠近解锁") {
                VStack(alignment: .leading, spacing: 10) {
                    InkToggle(title: "锁屏后自动解锁",
                              tip: "★ 主设备在场且信号达到解锁强度时自动解锁；主动按快捷键锁屏会保护至离开后再回来",
                              isOn: Binding(get: { m.autoUnlock }, set: { m.setAutoUnlock($0) }))

                    if m.autoUnlock && m.manualLockProtected {
                        statusNotice(
                            icon: "lock.shield.fill",
                            tint: Theme.caution,
                            text: "当前为主动锁屏保护中，暂挂自动解锁，待主设备离开后再回到附近自动恢复。"
                        )
                    }

                    SubRow {
                        InkToggle(title: "屏幕休眠时不主动唤醒",
                                  tip: "显示器黑屏后半夜路过或床边翻身不亮屏，仅在你手动碰键鼠点亮屏幕时自动秒解",
                                  isOn: Binding(get: { m.unlockOnlyWhenDisplayAwake },
                                                set: { m.setUnlockOnlyWhenDisplayAwake($0) }))
                    }
                    .opacity(m.autoUnlock ? 1 : 0.45)
                    .allowsHitTesting(m.autoUnlock)
                }
            }

            // 3. 离开后自动锁屏 + 离开延迟
            Section(title: "离开锁屏") {
                VStack(alignment: .leading, spacing: 10) {
                    InkToggle(title: "离开后自动锁屏",
                              tip: "信号持续弱于锁屏强度并达到离开延迟后自动锁屏；无设备手动解锁或正在操作键鼠时自动保护防误锁",
                              isOn: Binding(get: { m.autoLock }, set: { m.setAutoLock($0) }))

                    if m.autoLock && m.manualUnlockProtected {
                        statusNotice(
                            icon: "hand.raised.fill",
                            tint: Theme.signal,
                            text: "当前为无设备手动解锁会话，已暂挂自动锁屏，待信任设备重新回到附近后自动恢复。"
                        )
                    }

                    SubRow {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text("离开判定延迟")
                                    .font(Theme.text(11.5, .medium))
                                    .foregroundStyle(Theme.ink2)
                                Image(systemName: "info.circle")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Theme.ink4)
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
                        }
                        .contentShape(Rectangle())
                        .hoverTip(m.delay < 1
                                  ? "0 秒：越过锁屏阈值立刻锁屏；若信号抖动可能频繁锁屏。"
                                  : "避免起身倒水、拿快递等短暂离开就误锁屏。")
                    }
                    .opacity(m.autoLock ? 1 : 0.45)
                    .allowsHitTesting(m.autoLock)
                }
            }
        }
    }

    // MARK: - 页签 3：通用（安全与系统权限、启动外观、更新点赞、教程诊断）

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. 安全凭据与本机运行权限
            Section(title: "安全与权限") {
                VStack(alignment: .leading, spacing: 10) {
                    // 开机登录密码
                    HStack(spacing: 10) {
                        let pwTint: Color = m.keychainBlocked ? Theme.caution : (m.hasPassword ? Theme.present : Theme.signal)
                        Image(systemName: m.keychainBlocked ? "key.slash.fill" : "key.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(pwTint)
                            .frame(width: 28, height: 28)
                            .background(
                                pwTint.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: OSCorners.current.badge, style: .continuous)
                            )

                        VStack(alignment: .leading, spacing: 1) {
                            Text("开机登录密码")
                                .font(Theme.text(12.5, .medium))
                                .foregroundStyle(Theme.ink)
                            Text(m.keychainBlocked
                                 ? "钥匙串读取曾被拒绝，点右侧重新放行"
                                 : (m.hasPassword ? "已加密存放在本机登录钥匙串，不同步 iCloud" : "仅用于自动填密与锁屏自动解锁"))
                                .font(Theme.text(10.5))
                                .foregroundStyle(Theme.ink2)
                        }

                        Spacer(minLength: 8)

                        if m.keychainBlocked {
                            Button("允许钥匙串") { m.retryKeychainAccess() }
                                .controlSize(.small)
                                .liquidGlassButton(prominent: true, tint: Theme.caution)
                                .focusEffectDisabled()
                        }

                        Button(m.hasPassword ? "修改密码" : "设置密码") {
                            showPasswordSheet = true
                        }
                        .controlSize(.small)
                        .liquidGlassButton(prominent: !m.hasPassword && !m.keychainBlocked)
                        .focusEffectDisabled()
                    }

                    Rectangle().fill(Theme.hair2).frame(height: 0.75)

                    // NearbyPass 自身辅助功能权限
                    HStack(spacing: 10) {
                        let axColor: Color = m.axTrusted ? Theme.present : Theme.caution
                        Image(systemName: m.axTrusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(axColor)
                            .frame(width: 28, height: 28)
                            .background(
                                axColor.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: OSCorners.current.badge, style: .continuous)
                            )

                        VStack(alignment: .leading, spacing: 1) {
                            Text("辅助功能权限")
                                .font(Theme.text(12.5, .medium))
                                .foregroundStyle(Theme.ink)
                            Text(m.axTrusted ? "已授权，自动填密与解锁正常工作" : "未授权，三个核心功能暂无法工作")
                                .font(Theme.text(10.5))
                                .foregroundStyle(Theme.ink2)
                        }

                        Spacer(minLength: 8)

                        if m.axTrusted {
                            statusTag("已授权", tint: Theme.present)
                        } else {
                            Button("去授权") { openAccessibilitySettings() }
                                .controlSize(.small)
                                .liquidGlassButton(prominent: true, tint: Theme.caution)
                                .focusEffectDisabled()
                        }
                    }
                }
            }

            // 2. 启动与外观
            Section(title: "启动与外观") {
                VStack(alignment: .leading, spacing: 10) {
                    InkToggle(title: "登录时自动启动",
                              tip: "开机登录后静默驻留菜单栏，不弹出设置窗口",
                              isOn: Binding(get: { m.launchAtLogin }, set: { m.setLaunchAtLogin($0) }))

                    if let problem = m.loginItemProblem {
                        warn("登录项设置失败：\(problem)")
                    } else if m.loginItemNeedsApproval {
                        warn("需要在「系统设置 › 通用 › 登录项」里允许 NearbyPass")
                    }

                    Rectangle().fill(Theme.hair2).frame(height: 0.75)

                    InkToggle(title: "在菜单栏显示图标",
                              tip: "隐藏后后台功能照常运行，重新打开 NearbyPass 即可回到设置",
                              isOn: Binding(get: { m.showInMenuBar },
                                            set: { m.setShowInMenuBar($0) }))
                }
            }

            // 3. 版本与支持（更新提前 + GitHub 点赞）
            Section(title: "版本与支持") {
                HStack(spacing: 10) {
                    if let appIcon = NSApp.applicationIconImage {
                        Image(nsImage: appIcon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 32, height: 32)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("NearbyPass")
                                .font(Theme.text(13, .semibold))
                                .foregroundStyle(Theme.ink)
                            Text("v\(Updater.currentVersion)")
                                .font(Theme.mono(10.5, .medium))
                                .foregroundStyle(Theme.ink2)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                        }
                        Text("开源免费 · 欢迎在 GitHub 点 Star 支持更新")
                            .font(Theme.text(10.5))
                            .foregroundStyle(Theme.ink3)
                    }

                    Spacer(minLength: 6)

                    LiquidGlassContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            Button {
                                Updater.shared.checkInteractive()
                            } label: {
                                Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                                    .font(Theme.text(11.5, .medium))
                            }
                            .controlSize(.small)
                            .liquidGlassButton()
                            .focusEffectDisabled()

                            Button {
                                NSWorkspace.shared.open(Self.githubRepoURL)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Theme.star)
                                    Text("去点赞")
                                        .font(Theme.text(11.5, .medium))
                                }
                            }
                            .controlSize(.small)
                            .liquidGlassButton()
                            .focusEffectDisabled()
                            .hoverTip("打开 GitHub 项目主页给 NearbyPass 点 Star")
                        }
                    }
                }
            }

            // 4. 帮助与诊断
            Section(title: "帮助与诊断") {
                LiquidGlassContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            TutorialWindow.shared.show()
                        } label: {
                            Label("使用教程", systemImage: "book.pages")
                                .font(Theme.text(11.5, .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .liquidGlassButton()
                        .focusEffectDisabled()
                        .hoverTip("重新查看 5 步快速上手引导")

                        Button {
                            Diagnostics.export()
                        } label: {
                            Label("导出诊断", systemImage: "square.and.arrow.down")
                                .font(Theme.text(11.5, .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .liquidGlassButton()
                        .focusEffectDisabled()
                        .hoverTip("把系统信息、设备列表与脱敏日志写为 txt，提 Issue 时拖进输入框即可")

                        Button {
                            Diagnostics.openNewIssue()
                        } label: {
                            Label("提 Issue", systemImage: "text.bubble")
                                .font(Theme.text(11.5, .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .liquidGlassButton()
                        .focusEffectDisabled()
                        .hoverTip("打开 GitHub Issue 页面反馈问题或建议")
                    }
                }
            }
        }
    }

    // MARK: - 通用组件与辅助

    private func openAccessibilitySettings() {
        AX.promptTrust()
        NSWorkspace.shared.open(Self.accessibilitySettingsURL)
    }

    private func statusNotice(icon: String, tint: Color, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10))
            Text(text)
                .font(Theme.text(11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            tint.opacity(0.11),
            in: RoundedRectangle(cornerRadius: OSCorners.current.inset, style: .continuous)
        )
    }

    private func statusTag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(Theme.text(10.5, .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 3.5)
            .background(tint.opacity(0.14), in: Capsule())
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

// MARK: - 顶部液态玻璃页签按钮

private struct TopNavTabButton: View {
    let tab: SettingsTab
    let selected: Bool
    let showWarningDot: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: tab.symbol)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.ink : Theme.ink2)

                Text(tab.title)
                    .font(Theme.text(11.5, selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.ink : Theme.ink2)

                if showWarningDot {
                    Circle()
                        .fill(Theme.caution)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background {
                if selected {
                    Capsule()
                        .fill(colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.085))
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.22) : Color.white.opacity(0.75),
                                    lineWidth: 0.75
                                )
                        }
                        .matchedGeometryEffect(id: "settingsTopTabIndicator", in: namespace)
                } else if hovered {
                    Capsule()
                        .fill(Color.primary.opacity(0.06))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(TactilePressButtonStyle())
        .focusEffectDisabled()
        .keyboardShortcut(tab.shortcutKey, modifiers: .command)
        .onHover { hovered = $0 }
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
