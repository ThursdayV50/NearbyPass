// FieldView.swift — 悬浮光学距离场（雷达线条直接穿透 .clear 液态玻璃圆章与遥测胶囊产生透镜折射）

import SwiftUI

struct DistanceField: View {
    var rssi: Int?
    var unlock: Int
    var lock: Int
    var host: HostKind = HostModel.current.kind
    var deviceName: String? = nil
    var present: Bool = true
    var placeholderName: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var shownRSSI: Double = -60
    @State private var shownUnlock: Double = -80
    @State private var shownLock: Double = -95
    @State private var pulse: Double = 0
    @State private var moveTask: Task<Void, Never>? = nil

    private let dbmNear: Double = -40
    private let dbmFar: Double = -95

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let scale = max(0.55, side / 332)

            ZStack {
                // 克制的中性银白/石墨中心柔光，去掉彩色发光晕
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.04),
                                .clear
                            ],
                            center: .center,
                            startRadius: 10 * scale,
                            endRadius: 150 * scale
                        )
                    )

                Canvas { ctx, size in
                    draw(&ctx, size: size, scale: scale)
                }

                // 中央 .clear.interactive() 液态玻璃圆章：直接浮在十字坐标轴与内环之上折射光线
                hostMedallion(scale: scale)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear {
            shownUnlock = Double(unlock)
            shownLock = Double(lock)
            shownRSSI = Double(rssi ?? unlock - 8)
        }
        .onChange(of: rssi) { _, v in
            animate(to: v.map(Double.init), current: $shownRSSI)
        }
        .onChange(of: unlock) { _, v in
            animate(to: Double(v), current: $shownUnlock)
        }
        .onChange(of: lock) { _, v in
            animate(to: Double(v), current: $shownLock)
        }
        .onChange(of: present) { _, _ in
            withAnimation(.easeOut(duration: 0.55)) { pulse += 1 }
        }
    }

    // MARK: - 半径映射

    private func radius(_ dbm: Double, _ scale: CGFloat) -> CGFloat {
        let p = max(0, min(1, (dbmNear - dbm) / (dbmNear - dbmFar)))
        return (34 + 122 * pow(p, 1.32)) * scale
    }

    // MARK: - 雷达绘制

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, scale: CGFloat) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let rUnlock = radius(shownUnlock, scale)
        let rLock = radius(shownLock, scale)
        let rDevice = radius(shownRSSI, scale)
        let outer = radius(dbmFar, scale) + 10 * scale

        let isDark = colorScheme == .dark
        let ringBase = isDark ? Color.white : Color.black

        // 极细十字坐标轴（穿行于中央 .clear 玻璃圆章背后，提供肉眼可见的透镜折射参考线）
        var axes = Path()
        axes.move(to: CGPoint(x: c.x - outer, y: c.y))
        axes.addLine(to: CGPoint(x: c.x + outer, y: c.y))
        axes.move(to: CGPoint(x: c.x, y: c.y - outer))
        axes.addLine(to: CGPoint(x: c.x, y: c.y + outer))
        ctx.stroke(axes, with: .color(ringBase.opacity(isDark ? 0.08 : 0.06)), lineWidth: 0.75)

        // 外圈视野边界 + 中间刻度圆
        ctx.stroke(circle(c, outer), with: .color(ringBase.opacity(isDark ? 0.12 : 0.08)), lineWidth: 1)

        // 解锁内区极淡着色（克制，不泛蓝光晕）
        ctx.fill(
            circle(c, rUnlock),
            with: .color(Theme.signal.opacity(isDark ? 0.06 : 0.045))
        )

        // 迟滞带
        let band = Path { p in
            p.addEllipse(in: CGRect(x: c.x - rUnlock, y: c.y - rUnlock,
                                    width: rUnlock * 2, height: rUnlock * 2))
            p.addEllipse(in: CGRect(x: c.x - rLock, y: c.y - rLock,
                                    width: rLock * 2, height: rLock * 2))
        }
        ctx.fill(band, with: .color(ringBase.opacity(isDark ? 0.04 : 0.025)), style: FillStyle(eoFill: true))

        // 解锁环（实线）与锁屏环（虚线）
        ctx.stroke(circle(c, rUnlock), with: .color(Theme.signal.opacity(0.85)), lineWidth: 1.5)
        ctx.stroke(
            circle(c, rLock),
            with: .color(ringBase.opacity(isDark ? 0.26 : 0.22)),
            style: StrokeStyle(lineWidth: 1.2, dash: [4.5 * scale, 3.5 * scale])
        )

        // 环标签
        let gap = abs(rLock - rUnlock)
        let lockAngle = gap < 28 ? 338.0 : 320.0
        let unlockAngle = 206.0
        drawRingLabel(&ctx, "解锁 \(unlock)", at: c, r: rUnlock, deg: unlockAngle, color: Theme.signal, isDark: isDark)
        drawRingLabel(&ctx, "锁屏 \(lock)", at: c, r: rLock, deg: lockAngle,
                      color: isDark ? Color.white.opacity(0.76) : Color.black.opacity(0.60), isDark: isDark)

        // 设备实时光点
        if rssi != nil {
            let deg = 24.0 * .pi / 180
            let dp = CGPoint(x: c.x + rDevice * cos(deg), y: c.y + rDevice * sin(deg))
            let tint = present ? Theme.present : Theme.away

            var ray = Path()
            ray.move(to: CGPoint(x: c.x + 28 * scale * cos(deg), y: c.y + 28 * scale * sin(deg)))
            ray.addLine(to: dp)
            ctx.stroke(ray, with: .color(tint.opacity(0.32)), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))

            if pulse > 0 {
                let k = pulse.truncatingRemainder(dividingBy: 1)
                ctx.stroke(circle(dp, 6 + 16 * k * scale),
                           with: .color(tint.opacity(0.48 * (1 - k))), lineWidth: 1.5)
            }

            ctx.fill(circle(dp, 11.5 * scale), with: .color(tint.opacity(0.22)))
            ctx.fill(circle(dp, 4.8 * scale), with: .color(tint))
            ctx.stroke(circle(dp, 4.8 * scale), with: .color(.white.opacity(0.92)), lineWidth: 1.25)

            let name = placeholderName ? "主设备" : (deviceName ?? "主设备")
            let t1 = ctx.resolve(Text(name)
                .font(Theme.text(10.5, .semibold))
                .foregroundStyle(isDark ? .white : Color(white: 0.10)))
            let t2 = ctx.resolve(Text("\(Int(shownRSSI.rounded())) dBm")
                .font(Theme.mono(9.5, .medium))
                .foregroundStyle(isDark ? Color.white.opacity(0.78) : Color.black.opacity(0.62)))
            let box = CGSize(width: 200, height: 40)
            let w = max(t1.measure(in: box).width, t2.measure(in: box).width)
            let th = t1.measure(in: box).height

            let labelGap = 14 * scale
            let flip = dp.x + labelGap + w + 12 > size.width
            let anchor: UnitPoint = flip ? .topTrailing : .topLeading
            let tx = dp.x + (flip ? -labelGap : labelGap)
            let y1 = dp.y - 11 * scale
            let y2 = dp.y + 2.5 * scale

            let bx = flip ? tx - w - 6 : tx - 6
            let pillRect = CGRect(x: bx, y: y1 - 3.5, width: w + 12, height: th + (y2 - y1) + 6)
            let pillPath = Path(roundedRect: pillRect, cornerRadius: 8)
            ctx.fill(pillPath, with: .color(isDark ? Color(white: 0.10).opacity(0.76) : Color.white.opacity(0.84)))
            ctx.stroke(pillPath, with: .color(ringBase.opacity(isDark ? 0.18 : 0.10)), lineWidth: 0.8)

            ctx.draw(t1, at: CGPoint(x: tx, y: y1), anchor: anchor)
            ctx.draw(t2, at: CGPoint(x: tx, y: y2), anchor: anchor)
        }
    }

    private func circle(_ c: CGPoint, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    }

    private func drawRingLabel(_ ctx: inout GraphicsContext, _ text: String,
                               at c: CGPoint, r: CGFloat, deg: Double, color: Color, isDark: Bool) {
        let a = deg * .pi / 180
        let p = CGPoint(x: c.x + (r + 10) * cos(a), y: c.y + (r + 10) * sin(a))
        let t = ctx.resolve(Text(text).font(Theme.mono(9.5, .semibold)).foregroundStyle(color))
        let sz = t.measure(in: CGSize(width: 160, height: 30))
        let rect = CGRect(x: p.x - sz.width / 2 - 5.5, y: p.y - sz.height / 2 - 2,
                          width: sz.width + 11, height: sz.height + 4)
        let pill = Path(roundedRect: rect, cornerRadius: rect.height / 2)
        ctx.fill(pill, with: .color(isDark ? Color(white: 0.10).opacity(0.78) : Color.white.opacity(0.86)))
        ctx.stroke(pill, with: .color((isDark ? Color.white : Color.black).opacity(0.10)), lineWidth: 0.65)
        ctx.draw(t, at: p, anchor: .center)
    }

    // MARK: - 中央 .clear.interactive() 液态玻璃圆章（内嵌系统原生高清 3D 硬件图，悬停带水滴光泽与折射）

    private func hostMedallion(scale: CGFloat) -> some View {
        let diameter = 62 * scale
        return HostDeviceIcon(size: 38 * scale)
            .frame(width: diameter, height: diameter)
            .liquidGlassCircle(interactive: true, clear: true)
    }

    // MARK: - 平滑插值

    private func animate(to target: Double?, current: Binding<Double>) {
        guard let target else { return }
        let start = current.wrappedValue
        guard abs(target - start) > 0.05 else { return }
        moveTask?.cancel()
        moveTask = Task { @MainActor in
            let t0 = Date()
            let dur = 0.42
            while !Task.isCancelled {
                let p = min(1, Date().timeIntervalSince(t0) / dur)
                let e = 1 - pow(1 - p, 3)
                current.wrappedValue = start + (target - start) * e
                if p >= 1 { break }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
        }
    }
}

// MARK: - 左栏：悬浮大圆角雷达岛 + 通透 .clear 液态玻璃 HUD

struct FieldPane: View {
    @ObservedObject var m = AppModel.shared
    @Environment(\.colorScheme) private var colorScheme

    private var primary: DeviceVM? {
        m.devices.first(where: { $0.primary })
            ?? m.devices.first(where: { $0.trusted && $0.rssi != nil })
            ?? m.devices.first(where: { $0.trusted && !$0.isClassic })
    }

    private var shownRSSI: Int? {
        primary?.rssi ?? m.bestRSSI
    }

    private var titleName: String {
        if let p = primary { return p.name }
        return m.primaryName.isEmpty ? "未选主设备" : "\(m.primaryName) · 不在附近"
    }

    private var awayNote: String {
        if primary == nil, !m.primaryName.isEmpty { return "等待连接或广播" }
        if shownRSSI == nil { return "等待信号" }
        return m.unlockPrediction.ok ? "会自动解锁" : "不会解锁"
    }

    private var canUnlockNow: Bool {
        m.unlockPrediction.ok && primary != nil && shownRSSI != nil
    }

    var body: some View {
        ZStack {
            // 雷达本体铺满悬浮岛，让光环直接从上下两个 .clear 液态玻璃胶囊后方穿过
            DistanceField(
                rssi: shownRSSI,
                unlock: m.unlockThreshold,
                lock: m.lockThreshold,
                host: HostModel.current.kind,
                deviceName: primary?.name,
                present: m.presenceState == .present
            )
            .padding(.horizontal, 8)
            .padding(.vertical, 24)

            VStack {
                // 顶部通透液态玻璃徽章
                HStack(spacing: 8) {
                    Text("距离场")
                        .font(Theme.text(11, .semibold))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .liquidGlassCapsule(interactive: true, clear: true)

                    Spacer(minLength: 6)

                    Text(titleName)
                        .font(Theme.text(11, .medium))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .liquidGlassCapsule(interactive: true, clear: true)
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)

                Spacer()

                // 底部通透 .clear.interactive() 液态玻璃遥测胶囊
                LiquidGlassContainer(spacing: 10) {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("迟滞区间")
                                .font(Theme.text(10))
                                .foregroundStyle(Theme.ink2)
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text("\(abs(m.unlockThreshold - m.lockThreshold))")
                                    .font(Theme.mono(14.5, .bold))
                                    .foregroundStyle(Theme.ink)
                                    .monospacedDigit()
                                Text("dB")
                                    .font(Theme.mono(10))
                                    .foregroundStyle(Theme.ink3)
                            }
                        }

                        Rectangle()
                            .fill(Theme.hair)
                            .frame(width: 1, height: 26)

                        VStack(alignment: .trailing, spacing: 2) {
                            Text("此刻若锁屏")
                                .font(Theme.text(10))
                                .foregroundStyle(Theme.ink2)
                            HStack(spacing: 5) {
                                Image(systemName: canUnlockNow ? "lock.open.fill" : "lock.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(canUnlockNow ? Theme.present : Theme.ink2)
                                Text(awayNote)
                                    .font(Theme.text(12, .semibold))
                                    .foregroundStyle(canUnlockNow ? Theme.present : Theme.ink)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .liquidGlassConcentric(
                        minimum: OSCorners.current.hud,
                        fallbackRadius: OSCorners.current.hud,
                        interactive: true,
                        clear: true
                    )
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
        .concentricSurface(
            minimum: OSCorners.current.island,
            fallbackRadius: OSCorners.current.island,
            fill: colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.76),
            border: Theme.cardBorder(colorScheme),
            lineWidth: 1,
            shadowColor: .black.opacity(colorScheme == .dark ? 0.28 : 0.08),
            shadowRadius: 16,
            shadowY: 6
        )
    }
}
