// Theme.swift — Apple Liquid Glass 自适应视觉令牌与高透分组卡片

import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum Theme {

    // MARK: 自适应语义色

    /// 内容卡片表面（纯中性白 / 深空灰，高对比度，滚过液态玻璃边缘时形成干净折射）
    static func cardFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.062)
            : Color.white.opacity(0.84)
    }

    /// 镜面边缘高光渐变（左上亮、右下淡，还原玻璃/晶体受光感）
    static var specularBorder: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(0.55),
                Color.white.opacity(0.14),
                Color.white.opacity(0.26)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func cardBorder(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            colors: scheme == .dark
                ? [Color.white.opacity(0.20), Color.white.opacity(0.06), Color.white.opacity(0.12)]
                : [Color.white.opacity(0.92), Color.black.opacity(0.06), Color.white.opacity(0.65)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static let surfaceHover = Color.primary.opacity(0.055)
    static let sheet = Color(nsColor: .windowBackgroundColor)

    /// 4 级原生文本层次
    static let ink = Color.primary
    static let ink2 = Color.secondary
    static let ink3 = Color(nsColor: .tertiaryLabelColor)
    static let ink4 = Color(nsColor: .quaternaryLabelColor)

    static let hair = Color.primary.opacity(0.10)
    static let hair2 = Color.primary.opacity(0.065)

    /// 语义信号色
    static let signal = Color.accentColor
    static let signalSoft = Color.accentColor.opacity(0.14)
    static let present = Color.green
    static let caution = Color.orange
    static let away = Color.red
    static let star = Color.orange
    static let switchOn = Color.accentColor

    // MARK: 排版

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func label() -> Font {
        .system(size: 11.5, weight: .semibold)
    }
}

// MARK: - 晶透分组卡片（内容层，高清晰度，滚过液态玻璃浮层时形成清晰折射线条）

struct Section<Content: View>: View {
    let title: String
    var note: String? = nil
    var noteIsSignal: Bool = false
    var grouped: Bool = true
    @ViewBuilder var content: () -> Content

    @Environment(\.colorScheme) private var colorScheme
    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OSCorners.current.card, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(Theme.label())
                    .foregroundStyle(Theme.ink2)
                Spacer(minLength: 8)
                if let note {
                    Text(note)
                        .font(Theme.text(11))
                        .foregroundStyle(noteIsSignal ? Theme.signal : Theme.ink3)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 4)

            if grouped {
                content()
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        // 阴影仅挂在纯圆角底形上，走硬件 shadowPath，避免滚动时整张卡片离屏重绘
                        cardShape
                            .fill(Theme.cardFill(colorScheme))
                            .shadow(
                                color: .black.opacity(colorScheme == .dark ? 0.18 : 0.045),
                                radius: 10,
                                y: 3
                            )
                    }
                    .overlay {
                        cardShape
                            .strokeBorder(Theme.cardBorder(colorScheme), lineWidth: 0.9)
                            .allowsHitTesting(false)
                    }
            } else {
                content()
            }
        }
        .padding(.top, 16)
    }
}

/// 分组卡片内的从属设置区
struct SubRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OSCorners.current.inset, style: .continuous)
        content()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.04), in: shape)
            .overlay(shape.strokeBorder(Theme.hair2, lineWidth: 0.75))
    }
}

// MARK: - 指向浮现液态玻璃提示（零布局抖动、零裁切、不抢焦点）

struct HoverTipItem: Equatable {
    let text: String
    let anchorRect: CGRect
}

@MainActor
final class HoverTipController: ObservableObject {
    @Published private(set) var current: HoverTipItem?
    private var showWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?

    func enter(text: String, rect: CGRect) {
        hideWork?.cancel()
        hideWork = nil
        showWork?.cancel()

        // 已有气泡展示时直接丝滑切过去，首次浮现加 120ms 轻防抖避免快速划过乱闪
        let delay: TimeInterval = current == nil ? 0.12 : 0.03
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.spring(duration: 0.22, bounce: 0)) {
                self?.current = HoverTipItem(text: text, anchorRect: rect)
            }
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func exit(text: String) {
        showWork?.cancel()
        showWork = nil
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.current?.text == text else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                self.current = nil
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    func clear() {
        showWork?.cancel()
        hideWork?.cancel()
        current = nil
    }
}

private struct HoverTipControllerKey: EnvironmentKey {
    static let defaultValue: HoverTipController? = nil
}

extension EnvironmentValues {
    var hoverTipController: HoverTipController? {
        get { self[HoverTipControllerKey.self] }
        set { self[HoverTipControllerKey.self] = newValue }
    }
}

struct HoverTipModifier: ViewModifier {
    let tip: String?
    let spaceName: String
    @Environment(\.hoverTipController) private var controller
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        if let tip, !tip.isEmpty {
            content
                .background {
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { frame = geo.frame(in: .named(spaceName)) }
                            .onChange(of: geo.frame(in: .named(spaceName))) { _, next in
                                frame = next
                            }
                    }
                }
                .onHover { hovering in
                    if hovering {
                        controller?.enter(text: tip, rect: frame)
                    } else {
                        controller?.exit(text: tip)
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    func hoverTip(_ text: String?, in spaceName: String = "settingsRightPane") -> some View {
        modifier(HoverTipModifier(tip: text, spaceName: spaceName))
    }
}

/// 渲染在容器顶层的单实例液态玻璃提示气泡（自动避开上下边缘、不遮挡点击）
struct HoverTipOverlay: View {
    @ObservedObject var controller: HoverTipController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            if let item = controller.current {
                let showBelow = item.anchorRect.minY < 66
                let bubbleMaxW = min(320, max(200, geo.size.width - 40))
                let centerX = min(
                    max(bubbleMaxW / 2 + 16, item.anchorRect.midX),
                    geo.size.width - bubbleMaxW / 2 - 16
                )
                let yPos = showBelow
                    ? min(geo.size.height - 32, item.anchorRect.maxY + 22)
                    : max(26, item.anchorRect.minY - 22)

                tipBubble(item.text, maxWidth: bubbleMaxW)
                    .position(x: centerX, y: yPos)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.95))
                    )
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func tipBubble(_ text: String, maxWidth: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let label = HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.signal)
                .padding(.top, 1.5)
            Text(text)
                .font(Theme.text(11, .medium))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: maxWidth, alignment: .leading)

        if #available(macOS 26.0, *) {
            label
                .glassEffect(.regular, in: shape)
                .background {
                    shape
                        .fill(Color.black.opacity(0.001))
                        .shadow(
                            color: .black.opacity(colorScheme == .dark ? 0.34 : 0.14),
                            radius: 12,
                            y: 4
                        )
                }
        } else {
            label
                .background {
                    shape
                        .fill(.regularMaterial)
                        .shadow(
                            color: .black.opacity(colorScheme == .dark ? 0.34 : 0.14),
                            radius: 12,
                            y: 4
                        )
                }
                .overlay(shape.strokeBorder(Theme.specularBorder, lineWidth: 0.9))
        }
    }
}

// MARK: - 原生开关行（单行极简，说明支持指向浮现）

struct InkToggle: View {
    let title: String
    var subtitle: String? = nil
    var tip: String? = nil
    @Binding var isOn: Bool
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(Theme.text(12.5, .medium))
                        .foregroundStyle(Theme.ink)
                    if tip != nil {
                        Image(systemName: "info.circle")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(hovered ? Theme.ink2 : Theme.ink4)
                            .animation(.easeOut(duration: 0.14), value: hovered)
                    }
                }
                if let subtitle {
                    Text(subtitle)
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Theme.switchOn)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .hoverTip(tip)
    }
}

// MARK: - 勾选圆点

struct CheckCircle: View {
    let on: Bool
    var size: CGFloat = 17

    var body: some View {
        ZStack {
            Circle()
                .fill(on ? Theme.signal : Color.clear)
            Circle()
                .strokeBorder(on ? Theme.signal : Color.primary.opacity(0.28), lineWidth: 1.5)
            if on {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.56, weight: .bold))
                    .foregroundStyle(.white)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .frame(width: size, height: size)
        .animation(.spring(response: 0.25, dampingFraction: 0.78), value: on)
    }
}

// MARK: - 主设备星标

struct StarMark: View {
    let on: Bool
    var size: CGFloat = 15

    var body: some View {
        Image(systemName: on ? "star.fill" : "star")
            .font(.system(size: size, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? Theme.star : Color.primary.opacity(0.28))
            .shadow(color: on ? Theme.star.opacity(0.45) : .clear, radius: 5)
            .scaleEffect(on ? 1.06 : 1.0)
            .animation(.spring(response: 0.26, dampingFraction: 0.72), value: on)
    }
}

// MARK: - 本机机型与系统真实硬件图标（CoreTypes.bundle 原生高清 3D 设备图）

enum HostKind: String {
    case mini, macbookPro, macbookAir, laptop, imac, studio, pro, unknown

    /// 现代 SF Symbol 兜底（仅当系统取不到真实硬件图标时使用）
    var symbol: String {
        switch self {
        case .mini:       return "macmini.gen2"
        case .macbookPro: return "macbook.gen2"
        case .macbookAir: return "macbook.gen2"
        case .laptop:     return "macbook"
        case .imac:       return "desktopcomputer"
        case .studio:     return "macstudio"
        case .pro:        return "macpro.gen3"
        case .unknown:    return "desktopcomputer"
        }
    }

    var title: String {
        switch self {
        case .mini:       return "Mac mini"
        case .macbookPro: return "MacBook Pro"
        case .macbookAir: return "MacBook Air"
        case .laptop:     return "MacBook"
        case .imac:       return "iMac"
        case .studio:     return "Mac Studio"
        case .pro:        return "Mac Pro"
        case .unknown:    return "这台 Mac"
        }
    }

    static func from(model: String, utiIdentifier: String? = nil) -> HostKind {
        let id = (utiIdentifier ?? "").lowercased()
        if id.contains("macbookpro") { return .macbookPro }
        if id.contains("macbookair") { return .macbookAir }
        if id.contains("macbook") { return .laptop }
        if id.contains("macmini") { return .mini }
        if id.contains("macstudio") { return .studio }
        if id.contains("macpro") { return .pro }
        if id.contains("imac") { return .imac }

        if model.hasPrefix("MacBookPro") { return .macbookPro }
        if model.hasPrefix("MacBookAir") { return .macbookAir }
        if model.hasPrefix("MacBook") { return .laptop }
        if model.hasPrefix("iMac") { return .imac }
        if model.hasPrefix("Macmini") { return .mini }
        if model.hasPrefix("MacPro") { return .pro }
        if model.hasPrefix("Mac13,") || model.hasPrefix("Mac14,13") || model.hasPrefix("Mac14,14") {
            return .studio
        }
        if model == "Mac16,10" || model.hasPrefix("Mac16,") { return .mini }
        return .unknown
    }
}

struct HostInfo {
    let kind: HostKind
    let model: String
    let displayTitle: String
    let hardwareIcon: NSImage?
}

enum HostModel {
    private static var cached: HostInfo?

    static var current: HostInfo {
        if let cached { return cached }
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = ""
        if size > 0 {
            var buf = [CChar](repeating: 0, count: size)
            if sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 {
                model = String(cString: buf)
            }
        }

        let tagClass = UTTagClass(rawValue: "com.apple.device-model-code")
        let utType = model.isEmpty ? nil : UTType(tag: model, tagClass: tagClass, conformingTo: nil)
        let kind = HostKind.from(model: model, utiIdentifier: utType?.identifier)
        let localized = utType?.localizedDescription?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = (localized?.isEmpty == false) ? localized! : kind.title

        let rawIcon: NSImage? = utType.map { NSWorkspace.shared.icon(for: $0) }
            ?? NSImage(named: NSImage.computerName)
        let hiResIcon: NSImage? = rawIcon.flatMap { source in
            let copy = (source.copy() as? NSImage) ?? source
            copy.size = NSSize(width: 128, height: 128)
            return copy
        }

        let info = HostInfo(kind: kind, model: model, displayTitle: displayTitle, hardwareIcon: hiResIcon)
        cached = info
        return info
    }
}

/// 渲染本机真实苹果高清硬件图（如 2024 M4 Mac mini / MacBook Pro / Mac Studio），缺失时回退到现代 SF Symbol
struct HostDeviceIcon: View {
    var size: CGFloat
    var host: HostInfo = HostModel.current

    var body: some View {
        if let img = host.hardwareIcon {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .shadow(color: .black.opacity(0.16), radius: size * 0.08, y: size * 0.04)
        } else {
            Image(systemName: host.kind.symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: size * 0.65, weight: .medium))
                .foregroundStyle(.primary.opacity(0.85))
                .frame(width: size, height: size)
        }
    }
}
