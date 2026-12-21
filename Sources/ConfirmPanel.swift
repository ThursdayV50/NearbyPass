// ConfirmPanel.swift — F1 确认浮窗（SwiftUI 原生 Liquid Glass + 锚点方向弹簧动效 + 键盘确认）
//
// 设计与动效规范（综合 Apple HIG / Liquid Glass / Emil Kowalski / Jakub Krehel）：
//   1. 原生 SwiftUI 液态玻璃表面（macOS 26+ .glassEffect(.regular.interactive()) + GlassEffectContainer +
//      .buttonStyle(.glass / .glassProminent)；macOS 14/15 回退 .ultraThinMaterial + 镜面细描边），
//      外圈留 36pt 透明溢出区，确保弹簧缩放、位移与阴影绝不裁切。
//   2. 锚点感知入出场（Origin-Aware）+ WindowServer 级光学玻璃淡入淡出：
//      · 不在 .glassEffect 外层叠高斯模糊（避免破坏实时折射材质导致退场闪断）；
//      · 入场：SwiftUI 从锚点边缘以 scale 0.90 + 14pt 位移物理弹簧展开（.spring(duration: 0.36, bounce: 0.12)），
//        同步 WindowServer 光学玻璃 220ms 平滑淡入；
//      · 退场：SwiftUI 以 260ms 平滑缓出向锚点回缩（scale 1.0→0.90 + 14pt 回退），
//        同步 NSAnimationContext 240ms 柔和光学溶出（前段保持清晰可见、后段丝滑归零），绝不突兀消失。
//   3. 微交互：SF Symbol .contentTransition(.symbolEffect(.replace)) 图标语义变形、
//      .numericText(countsDown: true) 滚动倒计时 + 底部平滑进度细条、按钮 0.96 按压反馈、
//      Return（200ms 防误触）与 Esc 快捷键、全卡任意非按钮区流畅拖动。
//   4. 完整遵循「减弱动态效果（Reduce Motion）」：去除位移与缩放，保留干净的光学淡入淡出。
import AppKit
import QuartzCore
import SwiftUI

// MARK: - 窗口宿主（支持首击触发、Return/Esc 快捷键、任意区拖动）

final class KeyablePanel: NSPanel {
    var onReturnKey: (() -> Void)?
    var onEscapeKey: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: // Return / Keypad Enter
            onReturnKey?()
        case 53:     // Escape
            onEscapeKey?()
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onEscapeKey?()
    }
}

private final class ConfirmHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
}

/// 放在卡片底层非按钮区的原生拖窗句柄，确保 macOS 14–27 在 .glassEffect(.interactive()) 下也能丝滑拖动
private struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragSurfaceView { DragSurfaceView() }
    func updateNSView(_ nsView: DragSurfaceView, context: Context) {}

    final class DragSurfaceView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

// MARK: - 浮窗状态模型

@MainActor
private final class ConfirmPanelModel: ObservableObject {
    enum VisibilityState: Equatable {
        case hidden
        case visible
        case dismissing

        var isDismissingOrHidden: Bool {
            self == .hidden || self == .dismissing
        }
    }

    enum ContentState: Equatable {
        case prompt
        case working(String)
        case succeeded(String)
        case ended(String)

        var isInteractive: Bool {
            self == .prompt
        }

        var statusText: String? {
            switch self {
            case .working(let s), .succeeded(let s), .ended(let s): return s
            case .prompt: return nil
            }
        }
    }

    @Published var visibility: VisibilityState = .hidden
    @Published var content: ContentState = .prompt
    @Published var remaining: Int
    @Published var progress: CGFloat = 1.0

    let device: String
    let rssi: Int
    let reason: String
    let totalSeconds: Int
    let edge: ConfirmPanel.PlacementEdge
    let onAllow: () -> Void
    let onCancel: () -> Void

    init(
        device: String,
        rssi: Int,
        reason: String,
        totalSeconds: Int,
        edge: ConfirmPanel.PlacementEdge,
        onAllow: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.device = device
        self.rssi = rssi
        self.reason = reason
        self.totalSeconds = totalSeconds
        self.remaining = totalSeconds
        self.edge = edge
        self.onAllow = onAllow
        self.onCancel = onCancel
    }
}

// MARK: - SwiftUI Liquid Glass 确认卡片视图

private struct ConfirmPanelView: View {
    @ObservedObject var model: ConfirmPanelModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let cardSize = CGSize(width: 392, height: 184)
    static let bleed: CGFloat = 36

    private var cornerRadius: CGFloat {
        OSCorners.current.confirmPanel
    }

    /// 根据浮窗相对目标的贴靠方位决定缩放锚点（Origin-Aware Popover）
    private var originAnchor: UnitPoint {
        switch model.edge {
        case .below:    return .top
        case .above:    return .bottom
        case .right:    return .leading
        case .left:     return .trailing
        case .fallback: return .center
        }
    }

    /// 进出场方向位移（入场与退场对称 14pt，视觉轨迹连贯不突兀）
    private var motionOffset: CGSize {
        guard !reduceMotion else { return .zero }
        let dist: CGFloat
        switch model.visibility {
        case .hidden:     dist = 14
        case .dismissing: dist = 14
        case .visible:    return .zero
        }
        switch model.edge {
        case .below:    return CGSize(width: 0, height: -dist)
        case .above:    return CGSize(width: 0, height: dist)
        case .right:    return CGSize(width: -dist, height: 0)
        case .left:     return CGSize(width: dist, height: 0)
        case .fallback: return CGSize(width: 0, height: dist)
        }
    }

    private var cardScale: CGFloat {
        guard !reduceMotion else { return 1.0 }
        switch model.visibility {
        case .hidden:     return 0.90
        case .dismissing: return 0.90
        case .visible:    return 1.0
        }
    }

    private var statusSymbol: String {
        switch model.content {
        case .working:   return "key.fill"
        case .succeeded: return "checkmark.circle.fill"
        case .ended:     return "info.circle.fill"
        case .prompt:    return "dot.radiowaves.left.and.right"
        }
    }

    private var accentTint: Color {
        switch model.content {
        case .succeeded: return Theme.present
        case .ended:     return Theme.ink2
        default:         return Theme.signal
        }
    }

    private var isWorking: Bool {
        if case .working = model.content { return true }
        return false
    }

    private var isSucceeded: Bool {
        if case .succeeded = model.content { return true }
        return false
    }

    var body: some View {
        cardSurface
            .frame(width: Self.cardSize.width, height: Self.cardSize.height)
            .scaleEffect(cardScale, anchor: originAnchor)
            .offset(motionOffset)
            .padding(Self.bleed)
            .frame(
                width: Self.cardSize.width + Self.bleed * 2,
                height: Self.cardSize.height + Self.bleed * 2
            )
            .background(Color.clear)
    }

    @ViewBuilder
    private var cardSurface: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let inner = cardContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(WindowDragHandle())

        if #available(macOS 26.0, *) {
            // 外层容器使用 .regular（按钮保留原生交互玻璃），阴影走纯矢量 shadowPath，拖窗 120fps 零卡顿
            inner
                .glassEffect(.regular, in: shape)
                .background {
                    shape
                        .fill(Color.black.opacity(0.001))
                        .shadow(
                            color: .black.opacity(colorScheme == .dark ? 0.32 : 0.13),
                            radius: 16,
                            y: 7
                        )
                        .allowsHitTesting(false)
                }
        } else {
            inner
                .background {
                    shape
                        .fill(.ultraThinMaterial)
                        .shadow(
                            color: .black.opacity(colorScheme == .dark ? 0.36 : 0.16),
                            radius: 18,
                            y: 8
                        )
                }
                .overlay {
                    shape
                        .strokeBorder(Theme.specularBorder, lineWidth: 1)
                        .allowsHitTesting(false)
                }
        }
    }

    private var cardContent: some View {
        let iconRadius = max(8, cornerRadius - 16) // 同心圆角：outerRadius(26) - padding(16) = 10
        return VStack(spacing: 0) {
            // 顶部极轻拖拽微条
            Capsule()
                .fill(Color.primary.opacity(0.16))
                .frame(width: 32, height: 3.5)
                .padding(.top, 8)
                .padding(.bottom, 8)

            // 头部：动态语义图标 + 标题与来源
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: iconRadius, style: .continuous)
                        .fill(accentTint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                    Image(systemName: statusSymbol)
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(accentTint)
                        .contentTransition(.symbolEffect(.replace.downUp))
                        .symbolEffect(.pulse, isActive: isWorking)
                        .symbolEffect(.bounce, value: isSucceeded)
                        .symbolEffectsRemoved(reduceMotion)
                }
                .frame(width: 40, height: 40)
                .animation(.spring(duration: 0.30, bounce: 0), value: statusSymbol)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text("设备在附近，要填密码吗？")
                        .font(Theme.text(14.5, .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(model.reason)
                        .font(Theme.text(11.5))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)

            // 设备信号胶囊条（等宽数字防抖动）
            HStack(spacing: 8) {
                Circle()
                    .fill(Theme.present)
                    .frame(width: 6.5, height: 6.5)
                Text(model.device)
                    .font(Theme.text(12, .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                MiniBars(dbm: model.rssi, active: true, height: 10)
                Text("\(model.rssi) dBm")
                    .font(Theme.mono(11.5, .medium))
                    .foregroundStyle(Theme.ink2)
                    .monospacedDigit()
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045),
                in: RoundedRectangle(cornerRadius: max(8, iconRadius - 1), style: .continuous)
            )
            .padding(.horizontal, 16)
            .padding(.top, 12)

            Spacer(minLength: 8)

            // 底部交互行（交互态 ↔ 状态反馈态带柔焦平滑切换，退场时保持内容不突兀消失）
            ZStack {
                if model.content.isInteractive {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Text("\(model.remaining)s")
                                .font(Theme.mono(11, .medium))
                                .monospacedDigit()
                                .contentTransition(.numericText(countsDown: true))
                                .animation(.snappy(duration: 0.22), value: model.remaining)
                            Text("后取消 · Esc")
                                .font(Theme.text(11))
                        }
                        .foregroundStyle(Theme.ink3)

                        Spacer(minLength: 8)

                        LiquidGlassContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                Button("取消") {
                                    model.onCancel()
                                }
                                .controlSize(.regular)
                                .liquidGlassButton()
                                .focusEffectDisabled()

                                Button {
                                    model.onAllow()
                                } label: {
                                    HStack(spacing: 4) {
                                        Text("允许")
                                        Text("↩")
                                            .font(Theme.text(11.5, .medium))
                                            .opacity(0.85)
                                    }
                                    .padding(.horizontal, 4)
                                }
                                .controlSize(.regular)
                                .liquidGlassButton(prominent: true)
                                .focusEffectDisabled()
                            }
                        }
                    }
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.97))
                    )
                } else if let text = model.content.statusText {
                    HStack(spacing: 7) {
                        if isWorking {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        }
                        Text(text)
                            .font(Theme.text(12, .medium))
                            .foregroundStyle(isSucceeded ? Theme.present : Theme.ink2)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 28)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.97))
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            .animation(.spring(duration: 0.24, bounce: 0), value: model.content)

            // 底部 2.5pt 连续倒计时进度细条
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                    Capsule()
                        .fill(accentTint.opacity(0.80))
                        .frame(width: max(0, geo.size.width * model.progress))
                }
            }
            .frame(height: 2.5)
            .padding(.horizontal, 18)
            .padding(.bottom, 10)
        }
    }
}

// MARK: - 控制器

final class ConfirmPanel {

    static let shared = ConfirmPanel()

    enum PlacementEdge: Equatable {
        case below, above, right, left, fallback
    }

    struct Placement: Equatable {
        let origin: NSPoint
        let edge: PlacementEdge
    }

    private var panel: KeyablePanel?
    private var model: ConfirmPanelModel?
    private var countdown: Timer?
    private var watch: Timer?
    private var onAllow: (() -> Void)?
    private var isTargetActive: (() -> Bool)?
    private var finished = false
    private var submitted = false
    private var sessionID = 0
    private var presentedAt: TimeInterval = 0
    /// 刚弹出时的极短防误触窗口，避免用户在原窗口敲回车瞬间误确认授权
    private let returnGuardInterval: TimeInterval = 0.20

    private init() {}

    var isPresenting: Bool { panel != nil }

    /// 按主屏坐标系把 AX/CG 锚点（左上原点）转换为 AppKit 坐标（左下原点），
    /// 并选择最合理的浮窗位置：
    ///   1. 优先贴目标正下方（全屏控件锚定时用更紧凑的 12pt 间距）；
    ///   2. 下方贴近 Dock 时自动翻到正上方（大窗口锚点包含上方锁图标与标题，绝不压字）；
    ///   3. 上下都不够时按目标所在半屏自动朝屏幕内侧（左半屏→右，右半屏→左）展开；
    ///   4. 始终严格限制在目标所在屏幕的 visibleFrame 安全区内。
    static func computePlacement(
        panelSize: CGSize,
        anchorAX: CGRect?,
        gap: CGFloat = 18,
        screens: [(frame: CGRect, visibleFrame: CGRect)],
        fallbackScreen: (frame: CGRect, visibleFrame: CGRect)
    ) -> Placement {
        let margin: CGFloat = 16
        let primaryHeight = screens.first?.frame.height ?? fallbackScreen.frame.height

        func clamp(_ value: CGFloat, min lo: CGFloat, max hi: CGFloat) -> CGFloat {
            lo <= hi ? Swift.min(Swift.max(value, lo), hi) : lo
        }

        func safeRect(for screen: (frame: CGRect, visibleFrame: CGRect)) -> CGRect {
            let v = screen.visibleFrame
            let insetX = min(margin, max(0, (v.width - panelSize.width) / 2))
            let insetY = min(margin, max(0, (v.height - panelSize.height) / 2))
            return v.insetBy(dx: insetX, dy: insetY)
        }

        guard let ax = anchorAX, ax.width > 1, ax.height > 1 else {
            let safe = safeRect(for: fallbackScreen)
            let x = clamp(safe.midX - panelSize.width / 2, min: safe.minX, max: safe.maxX - panelSize.width)
            let y = clamp(safe.minY + (safe.height - panelSize.height) * 0.30, min: safe.minY, max: safe.maxY - panelSize.height)
            return Placement(origin: NSPoint(x: x, y: y), edge: .fallback)
        }

        let anchor = CGRect(
            x: ax.minX,
            y: primaryHeight - ax.maxY,
            width: ax.width,
            height: ax.height
        )
        let center = CGPoint(x: anchor.midX, y: anchor.midY)

        let targetScreen = screens.first(where: { $0.frame.contains(center) })
            ?? screens.max(by: { a, b in
                let ia = a.frame.intersection(anchor)
                let ib = b.frame.intersection(anchor)
                let areaA = ia.isNull ? 0 : ia.width * ia.height
                let areaB = ib.isNull ? 0 : ib.width * ib.height
                return areaA < areaB
            })
            ?? fallbackScreen

        let safe = safeRect(for: targetScreen)
        let centeredX = clamp(anchor.midX - panelSize.width / 2, min: safe.minX, max: safe.maxX - panelSize.width)

        // 1. 优先放在目标正下方
        let belowY = anchor.minY - gap - panelSize.height
        if belowY >= safe.minY {
            return Placement(
                origin: NSPoint(x: centeredX, y: clamp(belowY, min: safe.minY, max: safe.maxY - panelSize.height)),
                edge: .below
            )
        }

        // 2. 下方空间不足则放到正上方
        let aboveY = anchor.maxY + gap
        if aboveY + panelSize.height <= safe.maxY {
            return Placement(
                origin: NSPoint(x: centeredX, y: clamp(aboveY, min: safe.minY, max: safe.maxY - panelSize.height)),
                edge: .above
            )
        }

        // 3. 上下都放不下时按目标所在半屏朝屏幕内侧展开（靠左→右侧，靠右→左侧）
        let centeredY = clamp(anchor.midY - panelSize.height / 2, min: safe.minY, max: safe.maxY - panelSize.height)
        let onLeftHalf = anchor.midX < targetScreen.frame.midX
        let rightX = anchor.maxX + gap
        let leftX = anchor.minX - gap - panelSize.width
        if onLeftHalf {
            if rightX + panelSize.width <= safe.maxX {
                return Placement(origin: NSPoint(x: rightX, y: centeredY), edge: .right)
            }
            if leftX >= safe.minX {
                return Placement(origin: NSPoint(x: leftX, y: centeredY), edge: .left)
            }
        } else {
            if leftX >= safe.minX {
                return Placement(origin: NSPoint(x: leftX, y: centeredY), edge: .left)
            }
            if rightX + panelSize.width <= safe.maxX {
                return Placement(origin: NSPoint(x: rightX, y: centeredY), edge: .right)
            }
        }

        // 4. 全屏/超大窗口兜底
        let fallbackY = clamp(safe.minY + (safe.height - panelSize.height) * 0.22,
                              min: safe.minY, max: safe.maxY - panelSize.height)
        return Placement(origin: NSPoint(x: centeredX, y: fallbackY), edge: .fallback)
    }

    /// 显示确认浮窗。用户点「允许」或按 Return 才执行 onAllow；
    /// 点「取消」、按 Esc 或倒计时结束则放弃（默认 seconds=20 秒后自动取消）。
    func show(
        device: String,
        rssi: Int,
        reason: String,
        seconds: Int = 20,
        anchor: CGRect? = nil,
        tightAnchor: Bool = false,
        isTargetActive: @escaping () -> Bool,
        onAllow: @escaping () -> Void
    ) {
        sessionID += 1
        let currentSession = sessionID
        close(animated: false)
        finished = false
        submitted = false
        self.isTargetActive = isTargetActive
        self.onAllow = onAllow
        self.presentedAt = ProcessInfo.processInfo.systemUptime

        let total = max(3, seconds)
        let cardSize = ConfirmPanelView.cardSize
        let bleed = ConfirmPanelView.bleed

        let allScreens = NSScreen.screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let defaultRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let mainScreen = NSScreen.main.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
            ?? allScreens.first
            ?? (frame: defaultRect, visibleFrame: defaultRect)
        let placement = Self.computePlacement(
            panelSize: cardSize,
            anchorAX: anchor,
            gap: tightAnchor ? 12 : 18,
            screens: allScreens,
            fallbackScreen: mainScreen
        )

        let windowOrigin = NSPoint(x: placement.origin.x - bleed, y: placement.origin.y - bleed)
        let windowSize = NSSize(width: cardSize.width + bleed * 2, height: cardSize.height + bleed * 2)

        let p = KeyablePanel(
            contentRect: NSRect(origin: windowOrigin, size: windowSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        p.onReturnKey = { [weak self] in self?.handleReturnKey() }
        p.onEscapeKey = { [weak self] in self?.cancelTapped() }
        p.level = NSWindow.Level(rawValue: 1500)
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.isMovable = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false // 阴影由 SwiftUI Liquid Glass 卡片在 26pt 溢出区内自绘，避免硬框裁切
        p.animationBehavior = .none

        let vm = MainActor.assumeIsolated {
            ConfirmPanelModel(
                device: device,
                rssi: rssi,
                reason: reason,
                totalSeconds: total,
                edge: placement.edge,
                onAllow: { [weak self] in self?.allowTapped() },
                onCancel: { [weak self] in self?.cancelTapped() }
            )
        }
        let host = MainActor.assumeIsolated {
            let h = ConfirmHostingView(rootView: ConfirmPanelView(model: vm))
            h.sizingOptions = []
            return h
        }
        host.frame = NSRect(origin: .zero, size: windowSize)
        p.contentView = host

        self.model = vm
        self.panel = p

        // 首帧以 0.01 透明先创建 Liquid Glass 合成层，避免入场第一帧闪跳
        p.alphaValue = 0.01
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        p.orderFrontRegardless()

        // 下一帧同步启动：WindowServer 光学玻璃平滑淡入 + SwiftUI 物理弹簧位移缩放 + 倒计时条
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self, weak vm, weak p] in
            guard let self, let vm, let p, self.sessionID == currentSession, !self.finished else { return }
            let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = reduced ? 0.18 : 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                p.animator().alphaValue = 1.0
            }
            MainActor.assumeIsolated {
                withAnimation(reduced ? .easeOut(duration: 0.18) : .spring(duration: 0.36, bounce: 0.12)) {
                    vm.visibility = .visible
                }
                withAnimation(.linear(duration: Double(total))) {
                    vm.progress = 0.0
                }
            }
        }

        // 80ms 后温和补一次 key window，防止 SecurityAgent 抢回焦点导致敲回车没反应
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self, weak p] in
            guard let self, let p, self.sessionID == currentSession, !self.finished, !self.submitted else { return }
            NSApp.activate(ignoringOtherApps: true)
            p.makeKeyAndOrderFront(nil)
        }

        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        countdown = t

        let w2 = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.checkTarget()
        }
        RunLoop.main.add(w2, forMode: .common)
        watch = w2

        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            guard let self, self.sessionID == currentSession, !self.finished else { return }
            Log.info("确认浮窗超时兜底关闭")
            self.finished = true
            self.close(animated: true)
        }

        Log.info("确认浮窗已弹出（\(placement.edge)）num=\(p.windowNumber) card=\(Int(placement.origin.x)),\(Int(placement.origin.y)) \(Int(cardSize.width))x\(Int(cardSize.height))")
    }

    // MARK: - 键盘与按钮动作

    private func handleReturnKey() {
        let elapsed = ProcessInfo.processInfo.systemUptime - presentedAt
        guard elapsed >= returnGuardInterval else {
            Log.debug("忽略弹窗刚出现 \(Int(elapsed * 1000))ms 内的残余回车")
            return
        }
        allowTapped()
    }

    private func tick() {
        guard let vm = model, !finished, !submitted else { return }
        let next = MainActor.assumeIsolated { () -> Int in
            vm.remaining = max(0, vm.remaining - 1)
            return vm.remaining
        }
        if next <= 0 {
            finished = true
            close(animated: true)
            Log.info("确认浮窗超时，未填写")
        }
    }

    private func allowTapped() {
        guard !finished, !submitted else { return }
        submitted = true
        countdown?.invalidate()
        countdown = nil
        if let vm = model {
            MainActor.assumeIsolated {
                withAnimation(.spring(duration: 0.24, bounce: 0)) {
                    vm.content = .working("正在填写…")
                    vm.progress = 1.0
                }
            }
        }
        Log.info("用户确认「允许」，开始填写")
        onAllow?()
    }

    /// 供外部更新状态行
    func updateStatus(_ text: String) {
        let currentSession = sessionID
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sessionID == currentSession, let vm = self.model else { return }
            MainActor.assumeIsolated {
                withAnimation(.spring(duration: 0.26, bounce: 0.10)) {
                    if text.contains("已提交") {
                        vm.content = .succeeded(text)
                        vm.progress = 1.0
                    } else if text.contains("验证") || text.contains("填写") {
                        vm.content = .working(text)
                    } else {
                        vm.content = .ended(text)
                    }
                }
            }
        }
    }

    /// 完成收尾：延时关闭，给用户看一眼状态
    func finish(after delay: TimeInterval = 0.85) {
        let currentSession = sessionID
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.sessionID == currentSession else { return }
            self.finished = true
            self.close(animated: true)
        }
    }

    private func checkTarget() {
        guard !finished, !submitted, isTargetActive?() == false else { return }
        finished = true
        watch?.invalidate()
        watch = nil
        countdown?.invalidate()
        countdown = nil
        if let vm = model {
            MainActor.assumeIsolated {
                withAnimation(.spring(duration: 0.22, bounce: 0)) {
                    vm.content = .ended("认证提示已关闭")
                }
            }
        }
        finish(after: 0.65)
    }

    private func cancelTapped() {
        guard !finished else { return }
        finished = true
        close(animated: true)
        Log.info("用户取消确认浮窗，不填写")
    }

    func close(animated: Bool = false) {
        countdown?.invalidate()
        countdown = nil
        watch?.invalidate()
        watch = nil
        onAllow = nil
        isTargetActive = nil

        let dyingPanel = panel
        let dyingModel = model
        panel = nil
        model = nil

        guard let dyingPanel else { return }
        dyingPanel.onReturnKey = nil
        dyingPanel.onEscapeKey = nil

        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard animated, let dyingModel else {
            dyingPanel.orderOut(nil)
            return
        }

        // 退场：立刻禁用点击，同步执行 SwiftUI 向锚点回缩（260ms）+ WindowServer 整窗光学玻璃平滑溶出（240ms）
        // 不给 .glassEffect 叠外层模糊，彻底避免玻璃折射材质首帧闪断；动画完成后再 orderOut。
        dyingPanel.ignoresMouseEvents = true
        MainActor.assumeIsolated {
            withAnimation(reduced ? .easeOut(duration: 0.16) : .timingCurve(0.25, 0.85, 0.35, 1.0, duration: 0.26)) {
                dyingModel.visibility = .dismissing
            }
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = reduced ? 0.16 : 0.24
            // Material 标准平滑溶出曲线：前 80ms 保持足够不透明度让人眼看清卡片回缩与滑动轨迹，随后顺滑归零
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0)
            dyingPanel.animator().alphaValue = 0.0
        }, completionHandler: {
            dyingPanel.orderOut(nil)
        })
    }
}
