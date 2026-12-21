// AuthDialogHandler.swift — F1：系统授权弹窗与「密码」App 解锁自动填密
//
// 适配范围：
//   · SecurityAgent / SecurityAgentHelper（管理员授权、软件安装、钥匙串访问确认）
//   · coreautha / LocalAuthenticationRemoteService / coreauthd / userauthd（触控 ID / Apple Watch / 系统密码认证、sudo PAM 等）
//   · AuthorizationPromptService（macOS 26/27 系统权限授权提示）
//   · Apple「密码」App（含独立无按钮锁定页）与菜单栏「密码」（PasswordsMenuBarExtra）
//   · 「系统设置」内嵌认证页与授权 Sheet
//   · 「钥匙串访问」与「安装器」授权 Sheet
//   · CoreServicesUIAgent / UserNotificationCenter（仅限明确要求 Mac 登录/管理员密码的弹窗）
import AppKit
import ApplicationServices
import CoreGraphics
import Security

final class AuthDialogHandler {
    static let shared = AuthDialogHandler()

    private struct Target {
        let host: AuthHost
        let pid: pid_t
        let window: AXUIElement
        let scope: AXUIElement
        let isWindowRoot: Bool
        let isSheetOrPopover: Bool
        let bounds: CGRect

        func matches(_ other: Target) -> Bool {
            pid == other.pid && CFEqual(window, other.window) && CFEqual(scope, other.scope)
        }
    }

    private enum Prompt {
        case password(field: AXUIElement, submit: AXUIElement?)
        case usePassword(button: AXUIElement)

        func matches(_ other: Prompt) -> Bool {
            switch (self, other) {
            case (.password(let field, _), .password(let otherField, _)),
                 (.usePassword(let field), .usePassword(let otherField)):
                return CFEqual(field, otherField)
            default:
                return false
            }
        }
    }

    private static let skipContainerRoles: Set<String> = ["AXTable", "AXOutline", "AXWebArea"]

    private let scanQueue = DispatchQueue(label: "com.lcg.nearbypass.auth-scan", qos: .utility)
    private var scanTimer: DispatchSourceTimer?
    private var scanInFlight = false
    private var scanTickCount = 0
    private var hostCache: [pid_t: AuthHost?] = [:]
    private var handled: [(target: Target, prompt: Prompt)] = []
    private var cooldownUntil: Date?
    private(set) var busy = false

    private init() {}

    func start() {
        guard scanTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: scanQueue)
        timer.schedule(deadline: .now() + 0.5, repeating: .milliseconds(500), leeway: .milliseconds(150))
        timer.setEventHandler { [weak self] in
            self?.scanFromBackground()
        }
        timer.resume()
        scanTimer = timer
        Log.info("授权弹窗监听已启用（后台扫描 · 冷却 \(Int(Settings.shared.authCooldown)) 秒）")
    }

    private var canFill: Bool {
        let settings = Settings.shared
        return settings.authFillEnabled && !settings.paused && AX.isTrusted
            && SessionMonitor.shared.state == .unlocked
            && PresenceMonitor.shared.signalPresence == .present
    }

    /// 在后台串行队列执行窗口枚举与跨进程 AX 扫描，绝不阻塞主线程（拖动窗口零卡顿）
    private func scanFromBackground() {
        guard !scanInFlight else { return }
        scanInFlight = true

        // 主线程快速读一次轻量开关状态（纯内存属性，耗时微秒级）
        var shouldScan = false
        var hasHandled = false
        DispatchQueue.main.sync {
            shouldScan = self.canFill
                && !self.busy
                && !ConfirmPanel.shared.isPresenting
                && (self.cooldownUntil.map { Date() >= $0 } ?? true)
            hasHandled = !self.handled.isEmpty
        }

        guard shouldScan else {
            if !hasHandled {
                scanInFlight = false
                return
            }
            scanInFlight = false
            return
        }

        scanTickCount &+= 1
        let includeLargeRootScan = (scanTickCount % 2 == 0)
        let targets = collectAuthTargets(includeLargeRootScan: includeLargeRootScan)

        // 无可见认证目标且无历史记录时，连主线程都不用唤醒
        if targets.isEmpty && !hasHandled {
            scanInFlight = false
            return
        }

        // 预先在后台线程计算好锚点区域，避免主线程做 AX.all 聚类
        let prepared: [(target: Target, prompt: Prompt, anchor: CGRect, tight: Bool)] = targets.map { t, p in
            let info = Self.anchorBounds(for: t, prompt: p)
            return (t, p, info.bounds, info.tight)
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer { self.scanQueue.async { self.scanInFlight = false } }
            self.handleScannedTargets(prepared)
        }
    }

    private func handleScannedTargets(_ targets: [(target: Target, prompt: Prompt, anchor: CGRect, tight: Bool)]) {
        handled.removeAll { previous in
            !targets.contains { previous.target.matches($0.target) && previous.prompt.matches($0.prompt) }
        }
        guard canFill, !busy,
              !ConfirmPanel.shared.isPresenting,
              cooldownUntil.map({ Date() >= $0 }) ?? true else { return }

        guard let match = targets.first(where: { item in
            !handled.contains { $0.target.matches(item.target) && $0.prompt.matches(item.prompt) }
        }), KeychainStore.shared.hasPassword() else { return }

        let target = match.target
        let prompt = match.prompt
        handled.append((target, prompt))

        let presence = PresenceMonitor.shared
        let primary = Settings.shared.primaryDeviceID
        let name = primary.map(presence.displayName) ?? "信任设备在附近"
        let rssi = primary.flatMap(presence.liveRSSI) ?? presence.bestTrustedRSSI() ?? 0

        Log.info("检测到认证提示（\(target.host)），等待用户确认")
        ConfirmPanel.shared.show(
            device: name,
            rssi: rssi,
            reason: target.host.confirmReason,
            anchor: match.anchor,
            tightAnchor: match.tight,
            isTargetActive: { Self.currentPrompt(for: target)?.matches(prompt) == true }
        ) { [weak self] in
            self?.fill(target, approved: prompt)
        }
    }

    /// 计算确认浮窗的锚点区域：
    ///   · 紧凑的系统弹窗直接贴紧弹窗本体；
    ///   · 全屏或大尺寸窗口（如「密码」App / 系统设置）计算「锁图标 + 标题 + 副标题 + 输入框/按钮」整个锁定内容块的联合外框：
    ///     向下贴靠时紧贴密码框下方 12pt；贴近底部 Dock 被迫向上翻时，会整体避开上方的锁图标和提示文字，绝不压在文字上。
    private static func anchorBounds(for target: Target, prompt: Prompt) -> (bounds: CGRect, tight: Bool) {
        let isLargeRoot = target.isWindowRoot
            && !target.isSheetOrPopover
            && (target.bounds.width > 560 || target.bounds.height > 540)
        guard isLargeRoot else {
            return (target.bounds, false)
        }

        let control: AXUIElement
        switch prompt {
        case .password(let field, _): control = field
        case .usePassword(let button): control = button
        }
        guard let controlFrame = AX.frame(control), controlFrame.width > 10, controlFrame.height > 10 else {
            return (target.bounds, false)
        }

        var cluster = controlFrame
        let elements = AX.all(target.scope, limit: 240, skipChildrenOfRoles: skipContainerRoles)
        for el in elements {
            let role = AX.role(el)
            guard role == kAXStaticTextRole as String
                || role == "AXHeading"
                || role == kAXImageRole as String
                || role == kAXButtonRole as String else { continue }
            guard let f = AX.frame(el), f.width > 4, f.height > 4,
                  f.width < target.bounds.width * 0.75, f.height < 220 else { continue }
            let nearX = abs(f.midX - controlFrame.midX) <= max(220, controlFrame.width)
            let nearAboveOrAround = f.minY >= controlFrame.minY - 220 && f.maxY <= controlFrame.maxY + 20
            if nearX && nearAboveOrAround {
                cluster = cluster.union(f)
            }
        }

        // 兜底：若系统版本未将锁图标暴露为 AXImage，至少在输入框上方保留 150pt 保护高度，避免向上翻时盖住图标和标题
        let minProtectedTop = max(target.bounds.minY + 32, controlFrame.minY - 150)
        if minProtectedTop < cluster.minY {
            cluster = CGRect(
                x: cluster.minX,
                y: minProtectedTop,
                width: cluster.width,
                height: cluster.maxY - minProtectedTop
            )
        }
        return (cluster, true)
    }

    // MARK: - 窗口发现与分类

    private struct VisibleWindow {
        let pid: pid_t
        let bounds: CGRect
    }

    private static func visibleWindows() -> [VisibleWindow] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return [] }
        return list.compactMap { window in
            guard let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid != getpid(),
                  let raw = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  bounds.width >= 120, bounds.height >= 36 else { return nil }
            return VisibleWindow(pid: pid, bounds: bounds)
        }
    }

    /// 放宽 macOS 26/27 Liquid Glass 阴影与菜单栏弹窗箭头带来的边框差异，同时仍保证窗口确实在当前屏幕可见
    private static func matches(_ axBounds: CGRect, _ cgBounds: CGRect) -> Bool {
        if abs(axBounds.minX - cgBounds.minX) <= 48
            && abs(axBounds.minY - cgBounds.minY) <= 48
            && abs(axBounds.width - cgBounds.width) <= 64
            && abs(axBounds.height - cgBounds.height) <= 64 {
            return true
        }
        let inter = axBounds.intersection(cgBounds)
        guard !inter.isNull else { return false }
        let minArea = min(axBounds.width * axBounds.height, cgBounds.width * cgBounds.height)
        return minArea > 0 && (inter.width * inter.height) / minArea >= 0.5
    }

    private static func executablePath(for pid: pid_t) -> String? {
        // proc_pidpath 为纯内核系统调用，线程安全且比实例化 NSRunningApplication 快一个数量级
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            return String(cString: path)
        }
        if let appPath = NSRunningApplication(processIdentifier: pid)?.executableURL?.path, !appPath.isEmpty {
            return appPath
        }
        return nil
    }

    private static func host(_ pid: pid_t) -> AuthHost? {
        guard let path = executablePath(for: pid) else { return nil }
        return AuthHost(executablePath: path)
    }

    private func cachedHost(_ pid: pid_t) -> AuthHost? {
        if let entry = hostCache[pid] { return entry }
        let resolved = Self.host(pid)
        hostCache[pid] = resolved
        return resolved
    }

    private func collectAuthTargets(includeLargeRootScan: Bool) -> [(target: Target, prompt: Prompt)] {
        let visible = Self.visibleWindows()
        let byPID = Dictionary(grouping: visible, by: \.pid)
        let alivePIDs = Set(byPID.keys)
        if hostCache.count > alivePIDs.count + 16 {
            hostCache = hostCache.filter { alivePIDs.contains($0.key) }
        }
        var seen: Set<pid_t> = []
        var targets: [(Target, Prompt)] = []
        for entry in visible where seen.insert(entry.pid).inserted {
            let pid = entry.pid
            guard let host = cachedHost(pid) else { continue }
            let pidWindows = byPID[pid] ?? []
            targets.append(contentsOf: Self.promptsForPID(
                pid,
                host: host,
                visibleWindows: pidWindows,
                includeLargeRootScan: includeLargeRootScan
            ))
        }
        return targets
    }

    private static func promptsForPID(
        _ pid: pid_t,
        host: AuthHost,
        visibleWindows: [VisibleWindow],
        includeLargeRootScan: Bool = true
    ) -> [(target: Target, prompt: Prompt)] {
        let qualified = visibleWindows.filter { w in
            host.allowsCompactSurface
                ? (w.bounds.width >= 120 && w.bounds.height >= 36)
                : (w.bounds.width >= 180 && w.bounds.height >= 100)
        }
        guard !qualified.isEmpty else { return [] }

        var targets: [(Target, Prompt)] = []
        for window in AX.windows(for: pid) {
            guard !AX.isMinimized(window),
                  let bounds = AX.frame(window),
                  qualified.contains(where: { matches(bounds, $0.bounds) }) else { continue }

            // 优先扫描附着在窗口上的 Sheet / Popover；如果都没有命中的认证提示，再检查窗口本身
            let overlays = AX.sheetsAndPopovers(in: window)
            var foundOverlayPrompt = false
            for overlay in overlays {
                let target = Target(
                    host: host,
                    pid: pid,
                    window: window,
                    scope: overlay,
                    isWindowRoot: false,
                    isSheetOrPopover: true,
                    bounds: AX.frame(overlay) ?? bounds
                )
                if let prompt = prompt(in: target) {
                    targets.append((target, prompt))
                    foundOverlayPrompt = true
                }
            }
            if !foundOverlayPrompt {
                // 系统设置大主窗在没有附着 Sheet 时只需隔一拍（1 秒）扫一次内嵌认证页，显著降低跨进程 AX 负载
                let isLargeSystemSettingsRoot = host == .systemSettings
                    && bounds.width > 560 && bounds.height > 540
                if isLargeSystemSettingsRoot && !includeLargeRootScan {
                    continue
                }
                let target = Target(
                    host: host,
                    pid: pid,
                    window: window,
                    scope: window,
                    isWindowRoot: true,
                    isSheetOrPopover: AX.role(window) == kAXSheetRole as String
                        || AX.role(window) == kAXPopoverRole as String,
                    bounds: bounds
                )
                if let prompt = prompt(in: target) {
                    targets.append((target, prompt))
                }
            }
        }
        return targets
    }

    private static func visible(_ target: Target) -> Bool {
        guard !AX.isMinimized(target.window), let frame = AX.frame(target.window) else { return false }
        return visibleWindows().contains { $0.pid == target.pid && matches(frame, $0.bounds) }
    }

    private static func currentPrompt(for target: Target) -> Prompt? {
        guard visible(target) else { return nil }
        return prompt(in: target)
    }

    private static func prompt(in target: Target) -> Prompt? {
        let root = target.scope
        guard !AX.role(root).isEmpty else { return nil }

        let limit = (target.host.isPasswordsApp || target.host == .systemSettings) ? 600 : 300
        let elements = AX.all(root, limit: limit, skipChildrenOfRoles: skipContainerRoles)
        let snapshots = elements.enumerated().map { idx, el in
            snapshot(index: idx, element: el)
        }

        let subrole = AX.subrole(root)
        let isDialogOrModal = subrole == kAXDialogSubrole as String
            || subrole == kAXSystemDialogSubrole as String
            || (AX.attr(root, kAXModalAttribute as String) as? Bool) == true
        let context = AuthScopeContext(
            host: target.host,
            isWindowRoot: target.isWindowRoot,
            isSheetOrPopover: target.isSheetOrPopover,
            isDialogOrModal: isDialogOrModal,
            bounds: target.bounds
        )
        guard let decision = AuthPromptClassifier.classify(context: context, elements: snapshots) else {
            return nil
        }

        switch decision {
        case .password(let fieldIndex, let submitIndex):
            guard elements.indices.contains(fieldIndex) else { return nil }
            let submit = submitIndex.flatMap { elements.indices.contains($0) ? elements[$0] : nil }
            return .password(field: elements[fieldIndex], submit: submit)
        case .usePassword(let buttonIndex):
            guard elements.indices.contains(buttonIndex) else { return nil }
            return .usePassword(button: elements[buttonIndex])
        }
    }

    private static func snapshot(index: Int, element el: AXUIElement) -> AuthElementSnapshot {
        let role = AX.role(el)
        let subrole = AX.subrole(el)
        let enabled = AX.isEnabled(el)

        var texts: [String] = []
        var buttonLabels: [String] = []

        if role == kAXStaticTextRole as String || role == "AXHeading" {
            for attr in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                if let s = AX.string(el, attr), !s.isEmpty { texts.append(s) }
            }
        } else if subrole == kAXSecureTextFieldSubrole as String {
            // 绝不读取安全输入框的 kAXValueAttribute（避免触碰用户输入），只读占位符与辅助描述
            if let ph = AX.placeholder(el), !ph.isEmpty { texts.append(ph) }
            if let desc = AX.string(el, kAXDescriptionAttribute), !desc.isEmpty { texts.append(desc) }
            if let title = AX.string(el, kAXTitleAttribute), !title.isEmpty { texts.append(title) }
        } else if role == kAXButtonRole as String {
            for attr in [kAXTitleAttribute, kAXDescriptionAttribute] {
                if let s = AX.string(el, attr), !s.isEmpty { buttonLabels.append(s) }
            }
        }

        return AuthElementSnapshot(
            index: index,
            role: role,
            subrole: subrole,
            enabled: enabled,
            texts: texts,
            buttonLabels: buttonLabels
        )
    }

    // MARK: - 填写与提交

    private func fill(_ target: Target, approved: Prompt) {
        busy = true
        guard canFill, let prompt = Self.currentPrompt(for: target), prompt.matches(approved) else {
            finish("认证窗口已变化，未填写")
            return
        }
        switch prompt {
        case .password(let field, let submit):
            prepareToWrite(field: field, submit: submit, target: target)
        case .usePassword(let button):
            guard AX.press(button) == .success else {
                fail("请在系统提示中点击「使用密码」")
                return
            }
            waitForPassword(in: target, deadline: Date().addingTimeInterval(3.5))
        }
    }

    /// 点击「使用密码…」后等待密码框出现；兼容 coreautha / SecurityAgent 切换成新窗口或新 Sheet 的情况
    private func waitForPassword(in target: Target, deadline: Date) {
        guard canFill else {
            finish("状态已变化，未填写")
            return
        }
        if let prompt = Self.currentPrompt(for: target),
           case .password(let field, let submit) = prompt {
            handled.append((target, prompt))
            prepareToWrite(field: field, submit: submit, target: target)
            return
        }
        // 系统在切换「触控 ID → 密码」时可能替换整张 Sheet 或弹出新窗口，重新扫描同进程或关联认证宿主
        let fresh = collectAuthTargets(includeLargeRootScan: true)
        if let match = fresh.first(where: { candidate, prompt in
            guard case .password = prompt else { return false }
            if candidate.pid == target.pid { return true }
            return candidate.host == .localAuthentication || candidate.host == .authorizationAgent
        }), case .password(let field, let submit) = match.prompt {
            handled.append(match)
            prepareToWrite(field: field, submit: submit, target: match.target)
            return
        }

        guard Date() < deadline else {
            fail("未能确认切换后的密码框")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.waitForPassword(in: target, deadline: deadline)
        }
    }

    private func prepareToWrite(field: AXUIElement, submit: AXUIElement?, target: Target) {
        let needsFocusUpfront = submit == nil || target.host.isPasswordsApp || target.host == .localAuthentication
        guard needsFocusUpfront else {
            writePassword(to: field, submit: submit, target: target, allowFocusRetry: true)
            return
        }
        activateAndWaitForFocus(on: field, submit: submit, target: target, clickedFallback: false,
                                deadline: Date().addingTimeInterval(1.2))
    }

    private func activateTargetApp(for field: AXUIElement, target: Target) {
        let fieldPID = AX.pidOf(field)
        let app = NSRunningApplication(processIdentifier: target.pid)
            ?? NSRunningApplication(processIdentifier: fieldPID)
        if let app {
            NSApp.yieldActivation(to: app)
            app.activate(from: .current, options: [])
        }
        AX.focus(field)
    }

    private func activateAndWaitForFocus(
        on field: AXUIElement,
        submit: AXUIElement?,
        target: Target,
        clickedFallback: Bool,
        deadline: Date
    ) {
        guard canFill, let prompt = Self.currentPrompt(for: target),
              case .password(let currentField, let currentSubmit) = prompt,
              CFEqual(currentField, field) else {
            finish("认证窗口已变化，未填写")
            return
        }
        if Self.isFocused(field) {
            writePassword(to: field, submit: currentSubmit ?? submit, target: target, allowFocusRetry: false)
            return
        }
        guard Date() < deadline else {
            // 即使焦点没确认，也先尝试一次 AX.setValue（当存在提交按钮时可不依赖键盘焦点）
            if let s = currentSubmit ?? submit {
                writePassword(to: field, submit: s, target: target, allowFocusRetry: false)
            } else {
                fail("无法聚焦密码输入框，请手动输入")
            }
            return
        }

        activateTargetApp(for: field, target: target)
        var didClick = clickedFallback
        if !didClick && deadline.timeIntervalSinceNow < 0.75 {
            // 嵌入的 LAAuthenticationView / SwiftUI 锁定页有时需要点击输入框中心才能真正获得焦点
            _ = Injector.shared.click(element: field)
            didClick = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.activateAndWaitForFocus(
                on: field,
                submit: currentSubmit ?? submit,
                target: target,
                clickedFallback: didClick,
                deadline: deadline
            )
        }
    }

    private func writePassword(
        to field: AXUIElement,
        submit: AXUIElement?,
        target: Target,
        allowFocusRetry: Bool
    ) {
        let userTyped = AX.fieldHasText(field)
        if userTyped {
            completeSubmission(to: field, submit: submit, target: target, userTyped: true)
            return
        }

        // 在后台线程读钥匙串，绝不在主线程同步阻塞 SecItemCopyMatching（避免钥匙串弹窗导致界面卡死）
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let loaded = KeychainStore.shared.load()
            let status = KeychainStore.shared.lastStatus
            DispatchQueue.main.async {
                guard let self, self.busy else { return }
                guard var password = loaded, !password.isEmpty else {
                    if status == errSecInteractionNotAllowed {
                        Log.error("钥匙串拒绝读取密码，放弃填写")
                        self.finish("钥匙串拒绝读取密码，请先在提示中允许访问")
                    } else {
                        Log.error("密码为空，放弃填写")
                        self.finish("请先设置登录密码")
                    }
                    return
                }
                defer { KeychainStore.zeroString(&password) }

                let setErr = AX.setValue(field, password)
                // 部分 SwiftUI / RemoteView 安全框对 AX.setValue 返回 .success 但实际字数为 0
                let populated = (setErr == .success) && (AX.characterCount(field) != 0)
                if !populated {
                    if !Self.isFocused(field) {
                        if allowFocusRetry {
                            self.activateAndWaitForFocus(
                                on: field,
                                submit: submit,
                                target: target,
                                clickedFallback: false,
                                deadline: Date().addingTimeInterval(1.2)
                            )
                            return
                        }
                        self.fail("无法聚焦这个认证窗口，请手动输入")
                        return
                    }
                    guard Injector.shared.typeText(password, perCharDelayMS: 12, whileFocused: {
                        Self.isFocused(field)
                    }) else {
                        self.fail("无法写入这个认证窗口，请手动输入")
                        return
                    }
                }
                self.completeSubmission(to: field, submit: submit, target: target, userTyped: false)
            }
        }
    }

    private func completeSubmission(
        to field: AXUIElement,
        submit: AXUIElement?,
        target: Target,
        userTyped: Bool
    ) {
        let pressed = submit.map { AX.press($0) == .success } ?? false
        if !pressed {
            guard !userTyped else {
                finish("请在系统窗口中提交")
                return
            }
            if !Self.isFocused(field) {
                activateTargetApp(for: field, target: target)
                usleep(120_000)
            }
            guard Self.isFocused(field) else {
                finish("已填写，请在系统窗口中提交")
                return
            }
            Injector.shared.pressReturn()
        }
        ConfirmPanel.shared.updateStatus("等待系统验证…")
        verifySubmission(in: target, field: field, deadline: Date().addingTimeInterval(4))
    }

    private static func isFocused(_ field: AXUIElement) -> Bool {
        if let focused = AX.focusedElement() {
            if CFEqual(field, focused) { return true }
            if AX.isFocused(field) && AX.pidOf(focused) == AX.pidOf(field) { return true }
        }
        return false
    }

    private func verifySubmission(in target: Target, field: AXUIElement, deadline: Date) {
        guard case .password(let current, _)? = Self.currentPrompt(for: target), CFEqual(field, current) else {
            finish("已提交")
            return
        }
        guard Date() < deadline else {
            fail("认证窗口仍在，请检查密码或手动完成")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.verifySubmission(in: target, field: field, deadline: deadline)
        }
    }

    private func finish(_ status: String) {
        busy = false
        ConfirmPanel.shared.updateStatus(status)
        ConfirmPanel.shared.finish()
    }

    private func fail(_ reason: String) {
        cooldownUntil = Date().addingTimeInterval(Settings.shared.authCooldown)
        Log.warn("授权弹窗填写终止：\(reason)")
        finish(reason)
    }

    // MARK: - 只读结构诊断（不输出任何输入框值）

    static func debugDumpVisibleAuthHosts() -> String {
        let visible = visibleWindows()
        let byPID = Dictionary(grouping: visible, by: \.pid)
        var seen: Set<pid_t> = []
        var lines: [String] = ["=== 可见认证宿主窗口（AX=\(AX.isTrusted)）==="]
        for entry in visible where seen.insert(entry.pid).inserted {
            let pid = entry.pid
            guard let path = executablePath(for: pid) else { continue }
            let host = AuthHost(executablePath: path)
            guard host != nil || path.localizedCaseInsensitiveContains("auth")
                || path.localizedCaseInsensitiveContains("pass")
                || path.localizedCaseInsensitiveContains("security")
                || path.localizedCaseInsensitiveContains("keychain") else { continue }
            lines.append("PID \(pid) host=\(host.map { "\($0)" } ?? "未收录") path=\(path)")
            for win in AX.windows(for: pid) {
                let frame = AX.frame(win) ?? .zero
                let overlays = AX.sheetsAndPopovers(in: win)
                let els = AX.all(win, limit: 300, skipChildrenOfRoles: skipContainerRoles)
                let sec = els.filter { AX.subrole($0) == kAXSecureTextFieldSubrole as String }.count
                let txt = els.filter { AX.role($0) == kAXTextFieldRole as String }.count
                let btns = els.filter { AX.role($0) == kAXButtonRole as String }
                    .map { AX.label($0) }.filter { !$0.isEmpty }.prefix(8)
                lines.append("  win role=\(AX.role(win)) sub=\(AX.subrole(win)) frame=\(Int(frame.width))x\(Int(frame.height)) overlays=\(overlays.count) secure=\(sec) text=\(txt) btns=\(btns)")
            }
            if let host {
                let matched = promptsForPID(pid, host: host, visibleWindows: byPID[pid] ?? [])
                lines.append("  -> 命中数: \(matched.count)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
