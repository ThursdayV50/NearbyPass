// AppDelegate.swift — 装配与菜单栏
//
// 菜单只构建一次，之后只改标题与勾选状态。
// （每秒重建 NSMenu 会产生大量临时对象，是本进程内存的主要来源之一。）
import AppKit
import CoreText

private enum MenuBarIcon {
    enum Kind: Equatable {
        case present, deadzone, idle, paused
    }

    static let font: NSFont = {
        let base = NSFont.systemFont(ofSize: 12, weight: .medium)
        let rounded = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        let mono = rounded.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector
            ]]
        ])
        return NSFont(descriptor: mono, size: 12)
            ?? NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }()

    private static let cache: [Kind: NSImage] = [
        .present:  render(.present),
        .deadzone: render(.deadzone),
        .idle:     render(.idle),
        .paused:   render(.paused),
    ]

    static func image(for kind: Kind) -> NSImage {
        cache[kind] ?? render(kind)
    }

    /// 圆润的原生菜单栏模板图标（全圆弧 + 圆端帽，零尖角，自动适配浅/深色与 Liquid Glass 菜单栏）
    private static func render(_ kind: Kind) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let c = CGPoint(x: rect.midX, y: rect.midY)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            func fillCircle(radius: CGFloat, alpha: CGFloat) {
                ctx.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor)
                ctx.fillEllipse(in: CGRect(x: c.x - radius, y: c.y - radius,
                                           width: radius * 2, height: radius * 2))
            }

            func strokeArc(radius: CGFloat, startDeg: CGFloat, endDeg: CGFloat, width: CGFloat, alpha: CGFloat) {
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(alpha).cgColor)
                ctx.setLineWidth(width)
                ctx.addArc(center: c, radius: radius,
                           startAngle: startDeg * .pi / 180,
                           endAngle: endDeg * .pi / 180,
                           clockwise: false)
                ctx.strokePath()
            }

            switch kind {
            case .present:
                fillCircle(radius: 2.35, alpha: 1.0)
                strokeArc(radius: 4.9, startDeg: -38, endDeg: 38, width: 1.55, alpha: 0.92)
                strokeArc(radius: 4.9, startDeg: 142, endDeg: 218, width: 1.55, alpha: 0.92)
                strokeArc(radius: 7.35, startDeg: -42, endDeg: 42, width: 1.55, alpha: 0.65)
                strokeArc(radius: 7.35, startDeg: 138, endDeg: 222, width: 1.55, alpha: 0.65)

            case .deadzone:
                fillCircle(radius: 2.25, alpha: 0.92)
                strokeArc(radius: 5.2, startDeg: -40, endDeg: 40, width: 1.55, alpha: 0.68)
                strokeArc(radius: 5.2, startDeg: 140, endDeg: 220, width: 1.55, alpha: 0.68)

            case .idle:
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.68).cgColor)
                ctx.setLineWidth(1.6)
                ctx.strokeEllipse(in: CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9.0, height: 9.0))
                fillCircle(radius: 1.45, alpha: 0.45)

            case .paused:
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.78).cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: CGRect(x: c.x - 6.4, y: c.y - 6.4, width: 12.8, height: 12.8))
                ctx.setFillColor(NSColor.black.withAlphaComponent(0.88).cgColor)
                let leftBar = CGPath(roundedRect: CGRect(x: c.x - 2.9, y: c.y - 2.9, width: 2.1, height: 5.8),
                                     cornerWidth: 1.05, cornerHeight: 1.05, transform: nil)
                let rightBar = CGPath(roundedRect: CGRect(x: c.x + 0.8, y: c.y - 2.9, width: 2.1, height: 5.8),
                                      cornerWidth: 1.05, cornerHeight: 1.05, transform: nil)
                ctx.addPath(leftBar)
                ctx.addPath(rightBar)
                ctx.fillPath()
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private var statusItem: NSStatusItem!
    private var statusTimer: Timer?
    private var activityToken: NSObjectProtocol?
    private var lastMenuIconKind: MenuBarIcon.Kind?

    // 动态菜单项
    private var presenceItem: NSMenuItem!
    private var sessionItem: NSMenuItem!
    private var fillItem: NSMenuItem!
    private var unlockItem: NSMenuItem!
    private var lockItem: NSMenuItem!
    private var pauseItem: NSMenuItem!
    private var installItem: NSMenuItem!
    private var loginItem: NSMenuItem!

    // MARK: - 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.info("NearbyPass 启动 v\(Updater.currentVersion)")
        Settings.shared.migrateAutoAliasesIfNeeded()
        // 锁屏 / 屏保时别被 App Nap 降频，否则蓝牙采样和定时器会被拖慢甚至停摆
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .suddenTerminationDisabled],
            reason: "锁屏后仍需持续采样蓝牙信号以判断人是否在附近")
        // 启动时只读一次密码：既是为了登记日志脱敏，也是钥匙串的「热身」。
        // 任何授权框都发生在用户已登录、屏幕未锁的时候；锁屏自动解锁时就不再需要交互。
        let storedPassword = KeychainStore.shared.load()
        if let pw = storedPassword {
            Log.shared.registerSecret(pw)
        }
        Log.info("辅助功能权限: \(AX.isTrusted ? "已授权" : "未授权")；密码: \(storedPassword != nil ? "已保存" : "未设置")")

        applyMenuBarVisibility()

        // 关掉菜单栏图标后，重新打开 App 就是唯一入口：接收第二个实例的请求
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(showSettingsFromOutside),
            name: NSNotification.Name("com.lcg.nearbypass.showSettings"), object: nil)

        PresenceMonitor.shared.onUpdate = { [weak self] in
            self?.refreshStatus()
        }
        PresenceMonitor.shared.onSignalPresenceChange = LockReasonTracker.shared.onPresenceChange
        PresenceMonitor.shared.onPresenceChange = { [weak self] state in
            AutoLockHandler.shared.onPresenceChange(state)
            self?.refreshStatus()
        }

        SessionMonitor.shared.onChange = { [weak self] _ in
            self?.refreshStatus()
        }
        SessionMonitor.shared.onLock = {
            LockReasonTracker.shared.evaluateOnLock(
                nowPresence: PresenceMonitor.shared.signalPresence
            )
            AutoUnlockHandler.shared.onSessionLocked()
            AutoLockHandler.shared.onSessionLocked()
        }
        SessionMonitor.shared.onUnlock = { [weak self] in
            let wasAuto = AutoUnlockHandler.shared.consumeRecentAutoUnlock()
            AutoUnlockHandler.shared.onSessionUnlocked()
            AutoLockHandler.shared.onSessionUnlocked(
                presence: PresenceMonitor.shared.presence,
                wasAutoUnlock: wasAuto
            )
            LockReasonTracker.shared.reset()
            self?.refreshStatus()
        }
        SessionMonitor.shared.onDisplayWake = {
            AutoUnlockHandler.shared.onDisplayDidWake()
        }
        SessionMonitor.shared.start()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep(_:)),
            name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake(_:)),
            name: NSWorkspace.didWakeNotification, object: nil)

        AutoLockHandler.shared.start()
        AutoUnlockHandler.shared.start()
        AuthDialogHandler.shared.start()
        Updater.shared.startScheduling()

        // 状态变更已由 PresenceMonitor.onUpdate / SessionMonitor.onChange 实时推送，
        // 这里仅留 3 秒 .default 兜底定时器（拖动/滚动时自动避让，降低常驻唤醒）
        let t = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
        t.tolerance = 0.8
        RunLoop.main.add(t, forMode: .default)
        statusTimer = t

        refreshStatus()

        if !AX.isTrusted {
            Log.warn("辅助功能未授权 —— 三个功能都无法工作，弹出系统引导")
            AX.promptTrust()
        }

        let forceSettings = CommandLine.arguments.contains("--settings")
        let forceTutorial = CommandLine.arguments.contains("--tutorial")
        let previewConfirm = CommandLine.arguments.contains("--preview-confirm")
        let firstRun = !Settings.shared.hasCompletedOnboard

        // 开机自启时不许弹任何窗口：登录后应该只看到菜单栏那个图标。
        // 判据就用「登录项开着没有」——实测手动启动和 launchd 启动的进程环境完全一样
        // （XPC_SERVICE_NAME 都是 application.com.lcg.nearbypass.*、XPC_FLAGS 都是 1），
        // 没有任何环境变量能区分；而开了登录项之后最可能的情况就是登录时自动拉起。
        // 想让它弹窗随时可以加 --settings / --tutorial。
        let autoStarted = LoginItem.isEnabled && !forceSettings && !forceTutorial && !previewConfirm

        if previewConfirm {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let p = PresenceMonitor.shared
                let primary = Settings.shared.primaryDeviceID
                let name = primary.map(p.displayName) ?? "Xiaomi 17"
                let rssi = primary.flatMap(p.liveRSSI) ?? p.bestTrustedRSSI() ?? -54
                ConfirmPanel.shared.show(
                    device: name,
                    rssi: rssi,
                    reason: "为「密码」App 的解锁界面填入登录密码",
                    seconds: 20,
                    isTargetActive: { true }
                ) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        ConfirmPanel.shared.updateStatus("等待系统验证…")
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) {
                        ConfirmPanel.shared.updateStatus("已提交")
                        ConfirmPanel.shared.finish(after: 0.85)
                    }
                }
            }
        } else if forceTutorial || (firstRun && !autoStarted) {
            Log.info(forceTutorial ? "命令行要求看教程" : "第一次启动，展示教程")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                TutorialWindow.shared.show()
            }
        } else if forceSettings || (!Settings.shared.isConfigured && !autoStarted
                                    && !UserDefaults.standard.bool(forKey: "noAutoOpen")) {
            Log.info(forceSettings ? "命令行要求打开设置" : "尚未配置信任设备，打开设置引导")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                SettingsWindow.shared.show()
            }
        } else if autoStarted {
            Log.info("静默启动：不弹窗，只驻留菜单栏")
        }
    }

    @objc private func willSleep(_ notification: Notification) {
        PresenceMonitor.shared.setClassicSleeping(true)
    }

    @objc private func didWake(_ notification: Notification) {
        PresenceMonitor.shared.setClassicSleeping(false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        SessionMonitor.shared.stop()
        Log.info("NearbyPass 退出")
    }

    // MARK: - 菜单

    private func makeItem(_ title: String, _ action: Selector?, _ key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if action != nil { i.target = self }
        return i
    }

    /// 按设置决定菜单栏图标在不在
    func applyMenuBarVisibility() {
        if Settings.shared.showInMenuBar {
            guard statusItem == nil else { return }
            buildMenu()
            refreshStatus()
            Log.info("菜单栏图标已显示")
        } else {
            guard let item = statusItem else {
                Log.info("菜单栏图标已隐藏（本次启动不创建）")
                return
            }
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            lastMenuIconKind = nil
            Log.info("菜单栏图标已隐藏")
        }
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = MenuBarIcon.image(for: .idle)
            button.imagePosition = .imageLeading
            button.title = ""
            button.font = MenuBarIcon.font
            lastMenuIconKind = .idle
        }

        let menu = NSMenu()
        menu.delegate = self

        presenceItem = makeItem("状态：● 未知", nil)
        presenceItem.isEnabled = false
        menu.addItem(presenceItem)

        sessionItem = makeItem("会话：未知", nil)
        sessionItem.isEnabled = false
        menu.addItem(sessionItem)

        menu.addItem(.separator())

        fillItem = makeItem("授权弹窗自动填密", #selector(toggleAuthFill))
        menu.addItem(fillItem)

        unlockItem = makeItem("锁屏自动解锁", #selector(toggleAutoUnlock))
        menu.addItem(unlockItem)

        lockItem = makeItem("离开自动锁屏", #selector(toggleAutoLock))
        menu.addItem(lockItem)

        pauseItem = makeItem("暂停全部", #selector(togglePaused))
        menu.addItem(pauseItem)

        menu.addItem(.separator())

        menu.addItem(makeItem("打开 NearbyPass…", #selector(openSettings), ","))

        // 低频项统一收进「更多」子菜单，保持一级菜单高频直达、清爽好找
        let moreMenu = NSMenu(title: "更多")
        loginItem = makeItem("登录时自动启动", #selector(toggleLoginItem))
        moreMenu.addItem(loginItem)
        moreMenu.addItem(.separator())
        moreMenu.addItem(makeItem("使用教程…", #selector(openTutorial)))
        moreMenu.addItem(makeItem("检查更新…", #selector(checkUpdate)))
        moreMenu.addItem(makeItem("给项目点 Star…", #selector(openGitHub)))
        moreMenu.addItem(.separator())
        moreMenu.addItem(makeItem("权限自检…", #selector(showDiagnostics)))
        moreMenu.addItem(makeItem("导出诊断日志…", #selector(exportDiagnostics)))
        moreMenu.addItem(makeItem("查看原始日志", #selector(openLog)))
        installItem = makeItem("安装到「应用程序」", #selector(installToApplications))
        moreMenu.addItem(installItem)

        let moreItem = NSMenuItem(title: "更多", action: nil, keyEquivalent: "")
        moreItem.submenu = moreMenu
        menu.addItem(moreItem)

        menu.addItem(.separator())
        menu.addItem(makeItem("退出 NearbyPass", #selector(quit), "q"))

        statusItem.menu = menu
    }

    private let isInstalled: Bool = Bundle.main.bundleURL.standardizedFileURL.path == "/Applications/NearbyPass.app"

    func menuWillOpen(_ menu: NSMenu) {
        refreshMenuItems()
    }

    private func refreshStatus() {
        let p = PresenceMonitor.shared
        let s = Settings.shared

        let iconKind: MenuBarIcon.Kind
        if s.paused {
            iconKind = .paused
        } else {
            switch p.presence {
            case .present:  iconKind = .present
            case .deadzone: iconKind = .deadzone
            case .absent, .unknown: iconKind = .idle
            }
        }

        let bestRSSI = s.paused ? nil : p.bestTrustedRSSI()
        let rssiText = bestRSSI.map { " \($0)" } ?? ""

        if let button = statusItem?.button {
            if lastMenuIconKind != iconKind {
                button.image = MenuBarIcon.image(for: iconKind)
                lastMenuIconKind = iconKind
            }
            if button.title != rssiText {
                button.title = rssiText
            }
            let unlockProtected = AutoLockHandler.shared.isManualUnlockProtected
            let lockProtected = LockReasonTracker.shared.reason == .manual
            let suffix: String = {
                if unlockProtected { return " · 手动解锁保护（暂挂自动锁屏）" }
                if lockProtected { return " · 主动锁屏保护（暂挂自动解锁）" }
                return ""
            }()
            let tip = s.paused
                ? "NearbyPass · 已暂停"
                : ((bestRSSI.map { "NearbyPass · \(p.presence.rawValue) · \($0) dBm" }
                   ?? "NearbyPass · \(p.presence.rawValue)") + suffix)
            if button.toolTip != tip {
                button.toolTip = tip
            }
        }
    }

    /// 仅在点开菜单栏下拉菜单时更新菜单项与系统登录项 IPC 状态，避免后台每秒做无谓主线程 IPC
    private func refreshMenuItems() {
        guard statusItem != nil else { return }
        let p = PresenceMonitor.shared
        let s = Settings.shared

        let protectedSuffix: String = {
            if s.paused { return "（已暂停）" }
            if AutoLockHandler.shared.isManualUnlockProtected { return "（手动解锁保护中）" }
            if LockReasonTracker.shared.reason == .manual { return "（主动锁屏保护中）" }
            return ""
        }()
        if let r = p.bestTrustedRSSI() {
            presenceItem.title = "\(p.presence.symbol) \(p.presence.rawValue) · \(r) dBm\(protectedSuffix)"
            sessionItem.title = "会话：\(SessionMonitor.shared.state.rawValue) · 解锁 ≥\(s.unlockThreshold) / 锁屏 ≤\(s.lockThreshold)"
        } else {
            presenceItem.title = "\(p.presence.symbol) \(p.presence.rawValue)\(protectedSuffix)"
            if s.trustedDeviceIDs.contains(where: ClassicObservation.isClassic) {
                sessionItem.title = "会话：\(SessionMonitor.shared.state.rawValue) · 等待经典蓝牙读数"
            } else if s.isConfigured {
                sessionItem.title = "会话：\(SessionMonitor.shared.state.rawValue) · 暂无信号"
            } else {
                sessionItem.title = "尚未选择信任设备"
            }
        }

        fillItem.state = s.authFillEnabled ? .on : .off
        unlockItem.state = s.autoUnlockEnabled ? .on : .off
        lockItem.state = s.autoLockEnabled ? .on : .off
        loginItem.state = LoginItem.isEnabled ? .on : .off
        pauseItem.title = s.paused ? "恢复运行" : "暂停全部"
        installItem.isHidden = isInstalled
    }

    // MARK: - 动作

    @objc private func toggleAuthFill() {
        Settings.shared.authFillEnabled.toggle()
        Log.info("授权弹窗自动填密码 → \(Settings.shared.authFillEnabled ? "开" : "关")")
        refreshStatus()
    }

    @objc private func toggleAutoUnlock() {
        Settings.shared.autoUnlockEnabled.toggle()
        Log.info("锁屏自动解锁 → \(Settings.shared.autoUnlockEnabled ? "开" : "关")")
        refreshStatus()
    }

    @objc private func toggleAutoLock() {
        Settings.shared.autoLockEnabled.toggle()
        Log.info("远离自动锁屏 → \(Settings.shared.autoLockEnabled ? "开" : "关")")
        refreshStatus()
    }

    @objc private func toggleLoginItem() {
        let on = !LoginItem.isEnabled
        if let err = LoginItem.set(on) {
            Log.error("登录项设置失败：\(err)")
            Dialogs.info("登录项设置失败", err)
        } else {
            Log.info("登录项已\(on ? "启用" : "关闭")（\(LoginItem.statusText)）")
            if LoginItem.needsApproval {
                Dialogs.info("还差一步", "系统要求你到「系统设置 › 通用 › 登录项」里允许 NearbyPass。")
            }
        }
        refreshStatus()
    }

    @objc private func togglePaused() {
        Settings.shared.paused.toggle()
        Log.info("全局暂停 → \(Settings.shared.paused ? "是" : "否")")
        refreshStatus()
    }

    @objc private func openSettings() {
        MainActor.assumeIsolated { SettingsWindow.shared.show() }
    }

    @objc private func openTutorial() {
        MainActor.assumeIsolated { TutorialWindow.shared.show() }
    }

    @objc private func installToApplications() {
        let src = Bundle.main.bundleURL
        let dst = URL(fileURLWithPath: "/Applications/NearbyPass.app")
        do {
            try installAppBundle(from: src, to: dst)
            Log.info("已安装到 /Applications/NearbyPass.app")
            Notifier.post(title: "NearbyPass", body: "已安装到「应用程序」")
            NSWorkspace.shared.activateFileViewerSelecting([dst])
            refreshStatus()
        } catch {
            Log.error("安装失败: \(error.localizedDescription)")
            Notifier.post(title: "安装失败", body: error.localizedDescription)
        }
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: Log.shared.logFilePath))
    }

    @objc private func exportDiagnostics() {
        Diagnostics.export()
    }

    @objc private func checkUpdate() {
        Updater.shared.checkInteractive()
    }

    @objc private func openGitHub() {
        if let url = URL(string: "https://github.com/ThursdayV50/NearbyPass") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func showDiagnostics() {
        Dialogs.permissionCheck()
    }

    /// 没有可见窗口时再次打开 App（Dock 已在、菜单栏图标已隐藏）都会走到这里
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openSettings() }
        return true
    }

    @objc private func showSettingsFromOutside() {
        applyMenuBarVisibility()
        openSettings()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
