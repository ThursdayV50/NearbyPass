// GlassKit.swift — Apple Liquid Glass 原生封装（真通透折射 .clear + 交互高光 .interactive()）
//
// 为什么真液态玻璃看起来像「液态水滴」而不是「磨砂玻璃」：
//   1. 不再用旧版 NSVisualEffectView 整窗涂成平灰磨砂，而是用有层次的光学底布 + 内容直接从玻璃下穿行，
//      让 GPU 折射着色器（lensing）真正弯曲背后的光晕、线条与文字；
//   2. 悬浮胶囊/圆章/Dock 默认使用 SwiftUI.Glass.clear.interactive()，打开通透透镜折射与鼠标流动高光；
//   3. 多个相近玻璃件用 GlassEffectContainer + glassEffectID 编组，实现水滴融合与形变动画。

import SwiftUI
import AppKit

enum LiquidGlass {
    static var available: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

/// 按 macOS 主版本号自适应圆角体系：
///   · macOS 26 (Tahoe) / macOS 27+：大圆角（窗口 26pt），外围容器优先使用原生 ConcentricRectangle 自动贴合系统窗口曲率
///   · macOS 14 (Sonoma) / macOS 15 (Sequoia)：经典紧致圆角（窗口 10pt，避免大圆角与系统窗口违和）
struct OSCorners: Equatable {
    let usesConcentricWindow: Bool
    let island: CGFloat         // 左侧悬浮雷达岛（macOS 26+ 用 ConcentricRectangle 实时计算，此处作最小半径/回退值）
    let card: CGFloat           // 右侧设置分组卡片 & 设备面板
    let hud: CGFloat            // 雷达底部遥测液态玻璃胶囊
    let inset: CGFloat          // 卡片内部从属区（SubRow / 警告条）
    let badge: CGFloat          // 设备行图标底框
    let confirmPanel: CGFloat   // 授权确认浮窗

    static let current = forOSMajorVersion(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)

    static func forOSMajorVersion(_ major: Int) -> OSCorners {
        if major >= 26 {
            return OSCorners(
                usesConcentricWindow: true,
                island: 18,
                card: 16,
                hud: 14,
                inset: 10,
                badge: 9,
                confirmPanel: 26
            )
        }
        return OSCorners(
            usesConcentricWindow: false,
            island: 12,
            card: 10,
            hud: 10,
            inset: 7,
            badge: 7,
            confirmPanel: 14
        )
    }
}

/// 同心圆角容器表面：macOS 26/27+ 使用系统原生 ConcentricRectangle 自动与窗口圆角同心，
/// macOS 14/15 回退到平滑的 RoundedRectangle。
struct ConcentricSurfaceModifier<BorderStyle: ShapeStyle>: ViewModifier {
    var minimum: CGFloat
    var fallbackRadius: CGFloat
    var fill: Color
    var border: BorderStyle
    var lineWidth: CGFloat
    var shadowColor: Color = .clear
    var shadowRadius: CGFloat = 0
    var shadowY: CGFloat = 0

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let shape = ConcentricRectangle(
                corners: .concentric(minimum: .fixed(minimum)),
                isUniform: true
            )
            content
                .clipShape(shape)
                .background {
                    shape
                        .fill(fill)
                        .shadow(color: shadowColor, radius: shadowRadius, y: shadowY)
                }
                .overlay {
                    shape.stroke(border, lineWidth: lineWidth * 2)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
        } else {
            let shape = RoundedRectangle(cornerRadius: fallbackRadius, style: .continuous)
            content
                .clipShape(shape)
                .background {
                    shape
                        .fill(fill)
                        .shadow(color: shadowColor, radius: shadowRadius, y: shadowY)
                }
                .overlay {
                    shape.stroke(border, lineWidth: lineWidth * 2)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
        }
    }
}

/// 同心圆角液态玻璃修饰器：macOS 26/27+ 贴合外层容器圆角自动计算同心曲率
struct LiquidGlassConcentricModifier: ViewModifier {
    var minimum: CGFloat
    var fallbackRadius: CGFloat
    var tint: Color?
    var interactive: Bool
    var clear: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let shape = ConcentricRectangle(
                corners: .concentric(minimum: .fixed(minimum)),
                isUniform: true
            )
            let base: SwiftUI.Glass = clear ? .clear : .regular
            let tinted = tint.map { base.tint($0) } ?? base
            let finalGlass = interactive ? tinted.interactive() : tinted
            content.glassEffect(finalGlass, in: shape)
        } else {
            content.liquidGlassRect(
                cornerRadius: fallbackRadius,
                tint: tint,
                interactive: interactive,
                clear: clear
            )
        }
    }
}

// MARK: - 纯净中性苹果硬件画布（无蓝紫 AI 渐变，靠真实内容与几何线条穿过 .clear 液态玻璃产生折射）

struct LiquidCanvasBackdrop: View {
    var presence: PresenceState = .unknown
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        ZStack {
            // 纯中性银白（浅色）/ 深空石墨（深色），完全对齐 macOS 原生系统设置与 Finder 底色
            LinearGradient(
                colors: isDark
                    ? [Color(white: 0.105), Color(white: 0.075)]
                    : [Color(white: 0.955), Color(white: 0.922)],
                startPoint: .top,
                endPoint: .bottom
            )

            // 极克制的顶部柔光反射，模拟自然天光，不带任何蓝紫色偏
            LinearGradient(
                colors: [
                    Color.white.opacity(isDark ? 0.045 : 0.55),
                    .clear
                ],
                startPoint: .top,
                endPoint: UnitPoint(x: 0.5, y: 0.35)
            )
        }
    }
}

// MARK: - GlassEffectContainer 兼容包装

struct LiquidGlassContainer<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

// MARK: - 真液态玻璃表面修饰器（默认 .clear + .interactive()：通透透镜折射 + 光标高光）

struct LiquidGlassCapsuleModifier: ViewModifier {
    var tint: Color?
    var interactive: Bool
    var clear: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let base: SwiftUI.Glass = clear ? .clear : .regular
            let tinted = tint.map { base.tint($0) } ?? base
            let finalGlass = interactive ? tinted.interactive() : tinted
            content.glassEffect(finalGlass, in: .capsule)
        } else {
            content
                .background {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay {
                            if let tint { Capsule().fill(tint.opacity(0.16)) }
                        }
                }
                .overlay {
                    Capsule().strokeBorder(Theme.specularBorder, lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        }
    }
}

struct LiquidGlassRectModifier: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color?
    var interactive: Bool
    var clear: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            let base: SwiftUI.Glass = clear ? .clear : .regular
            let tinted = tint.map { base.tint($0) } ?? base
            let finalGlass = interactive ? tinted.interactive() : tinted
            content.glassEffect(finalGlass, in: shape)
        } else {
            content
                .background {
                    shape
                        .fill(.ultraThinMaterial)
                        .overlay {
                            if let tint { shape.fill(tint.opacity(0.16)) }
                        }
                }
                .overlay {
                    shape.strokeBorder(Theme.specularBorder, lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.12), radius: 14, y: 5)
        }
    }
}

struct LiquidGlassCircleModifier: ViewModifier {
    var tint: Color?
    var interactive: Bool
    var clear: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let base: SwiftUI.Glass = clear ? .clear : .regular
            let tinted = tint.map { base.tint($0) } ?? base
            let finalGlass = interactive ? tinted.interactive() : tinted
            content.glassEffect(finalGlass, in: .circle)
        } else {
            content
                .background {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .overlay {
                            if let tint { Circle().fill(tint.opacity(0.16)) }
                        }
                }
                .overlay {
                    Circle().strokeBorder(Theme.specularBorder, lineWidth: 1)
                }
        }
    }
}

struct LiquidGlassIDModifier<ID: Hashable & Sendable>: ViewModifier {
    let id: ID
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffectID(id, in: namespace)
        } else {
            content
        }
    }
}

// MARK: - 液态玻璃按钮样式与滚动边缘柔化

struct LiquidGlassButtonModifier: ViewModifier {
    var prominent: Bool
    var tint: Color?

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                if let tint {
                    content.buttonStyle(.glassProminent).tint(tint)
                } else {
                    content.buttonStyle(.glassProminent)
                }
            } else {
                if let tint {
                    content.buttonStyle(.glass).tint(tint)
                } else {
                    content.buttonStyle(.glass)
                }
            }
        } else {
            if prominent {
                if let tint {
                    content.buttonStyle(.borderedProminent).tint(tint)
                } else {
                    content.buttonStyle(.borderedProminent)
                }
            } else {
                content.buttonStyle(.bordered)
            }
        }
    }
}

struct LiquidScrollEdgeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            content
        }
    }
}

extension View {
    func liquidGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = true,
        clear: Bool = true
    ) -> some View {
        modifier(LiquidGlassCapsuleModifier(tint: tint, interactive: interactive, clear: clear))
    }

    func liquidGlassRect(
        cornerRadius: CGFloat = OSCorners.current.card,
        tint: Color? = nil,
        interactive: Bool = true,
        clear: Bool = true
    ) -> some View {
        modifier(LiquidGlassRectModifier(cornerRadius: cornerRadius, tint: tint, interactive: interactive, clear: clear))
    }

    func liquidGlassConcentric(
        minimum: CGFloat = OSCorners.current.hud,
        fallbackRadius: CGFloat = OSCorners.current.hud,
        tint: Color? = nil,
        interactive: Bool = true,
        clear: Bool = true
    ) -> some View {
        modifier(LiquidGlassConcentricModifier(
            minimum: minimum,
            fallbackRadius: fallbackRadius,
            tint: tint,
            interactive: interactive,
            clear: clear
        ))
    }

    func concentricSurface<S: ShapeStyle>(
        minimum: CGFloat,
        fallbackRadius: CGFloat,
        fill: Color,
        border: S,
        lineWidth: CGFloat = 1,
        shadowColor: Color = .clear,
        shadowRadius: CGFloat = 0,
        shadowY: CGFloat = 0
    ) -> some View {
        modifier(ConcentricSurfaceModifier(
            minimum: minimum,
            fallbackRadius: fallbackRadius,
            fill: fill,
            border: border,
            lineWidth: lineWidth,
            shadowColor: shadowColor,
            shadowRadius: shadowRadius,
            shadowY: shadowY
        ))
    }

    func liquidGlassCircle(
        tint: Color? = nil,
        interactive: Bool = true,
        clear: Bool = true
    ) -> some View {
        modifier(LiquidGlassCircleModifier(tint: tint, interactive: interactive, clear: clear))
    }

    func liquidGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        modifier(LiquidGlassIDModifier(id: id, namespace: namespace))
    }

    func liquidGlassButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        modifier(LiquidGlassButtonModifier(prominent: prominent, tint: tint))
    }

    func liquidScrollEdge() -> some View {
        modifier(LiquidScrollEdgeModifier())
    }
}

// MARK: - 液态玻璃状态胶囊

struct LiquidStatusPill: View {
    let text: String
    let dot: Color
    var tint: Color? = nil

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(dot)
                .frame(width: 7.5, height: 7.5)
                .shadow(color: dot.opacity(0.75), radius: 5)
            Text(text)
                .font(Theme.mono(11.5, .semibold))
                .foregroundStyle(.primary)
                .monospacedDigit()
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6.5)
        .liquidGlassCapsule(tint: tint, interactive: true, clear: true)
    }
}

// MARK: - 实时信号条（5 格，语义配色）

struct MiniBars: View {
    let dbm: Int?
    var active: Bool = true
    var height: CGFloat = 11

    private var lit: Int {
        guard let dbm else { return 0 }
        let t = (Double(dbm) + 95) / 55
        return max(0, min(5, Int((t * 5).rounded())))
    }

    private var barColor: Color {
        guard active else { return Theme.ink3 }
        if lit >= 4 { return Theme.present }
        if lit >= 2 { return Theme.signal }
        return Theme.caution
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(i < lit ? barColor : Color.primary.opacity(0.16))
                    .frame(width: 2.8, height: height * (0.42 + 0.145 * CGFloat(i)))
            }
        }
        .frame(height: height, alignment: .bottom)
    }
}
