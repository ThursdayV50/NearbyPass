import CoreBluetooth
import SwiftUI

struct DeviceDiscoveryView: View {
    @ObservedObject var model: AppModel
    var visibleRows = 4
    var onRename: ((DeviceVM) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    private let rowHeight: CGFloat = 50
    private let foldRowHeight: CGFloat = 36
    private var panelShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OSCorners.current.card, style: .continuous)
    }
    @State private var showUnnamed = false
    @State private var hoveredID: String? = nil

    var body: some View {
        let named = model.namedDisplayDevices
        let unnamed = model.unnamedDisplayDevices
        VStack(spacing: 0) {
            toolbar
            if let status = PresenceMonitor.shared.nameSearchStatus {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.signal)
                    Text(status)
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            Rectangle().fill(Theme.hair2).frame(height: 0.75)

            if named.isEmpty && unnamed.isEmpty {
                emptyState
                    .frame(minHeight: rowHeight * 2.4)
            } else if named.isEmpty && !showUnnamed {
                emptyState
                    .frame(minHeight: rowHeight * 2.0)
                Rectangle().fill(Theme.hair2).frame(height: 0.75)
                unnamedDisclosure(count: unnamed.count)
            } else {
                let shownDeviceRows = named.count + (showUnnamed ? unnamed.count : 0)
                let extraFoldHeight: CGFloat = unnamed.isEmpty ? 0 : foldRowHeight
                let totalHeight = CGFloat(shownDeviceRows) * rowHeight + extraFoldHeight
                let maxHeight = CGFloat(visibleRows) * rowHeight + extraFoldHeight
                // 仅在内容超出可视行数时才启用内部 ScrollView，避免与外层设置页 ScrollView 抢滚轮事件导致卡顿
                if totalHeight > maxHeight {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            deviceRowsContent(named: named, unnamed: unnamed)
                        }
                    }
                    .frame(height: maxHeight)
                } else {
                    VStack(spacing: 0) {
                        deviceRowsContent(named: named, unnamed: unnamed)
                    }
                    .frame(height: totalHeight)
                }
            }
        }
        .clipShape(panelShape)
        .background {
            // 阴影只绘制在底层纯形状上，避免给嵌套列表做离屏阴影模糊
            panelShape
                .fill(Theme.cardFill(colorScheme))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.18 : 0.045), radius: 10, y: 3)
        }
        .overlay { panelShape.strokeBorder(Theme.cardBorder(colorScheme), lineWidth: 0.9).allowsHitTesting(false) }
    }

    @ViewBuilder
    private func deviceRowsContent(named: [DeviceVM], unnamed: [DeviceVM]) -> some View {
        ForEach(named) { device in
            deviceRow(device)
                .frame(height: rowHeight)
                .overlay(alignment: .bottom) {
                    if device.id != named.last?.id || !unnamed.isEmpty {
                        Rectangle()
                            .fill(Theme.hair2)
                            .frame(height: 0.75)
                            .padding(.leading, 48)
                    }
                }
        }
        if !unnamed.isEmpty {
            unnamedDisclosure(count: unnamed.count)
                .overlay(alignment: .bottom) {
                    if showUnnamed {
                        Rectangle().fill(Theme.hair2).frame(height: 0.75)
                    }
                }
            if showUnnamed {
                ForEach(unnamed) { device in
                    deviceRow(device)
                        .frame(height: rowHeight)
                        .overlay(alignment: .bottom) {
                            if device.id != unnamed.last?.id {
                                Rectangle()
                                    .fill(Theme.hair2)
                                    .frame(height: 0.75)
                                    .padding(.leading, 48)
                            }
                        }
                }
            }
        }
    }

    private func unnamedDisclosure(count: Int) -> some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                showUnnamed.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: showUnnamed ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 12)
                Text("其他 \(count) 台未命名广播设备")
                    .font(Theme.text(11.5, .medium))
                    .foregroundStyle(Theme.ink2)
                Spacer(minLength: 8)
                Text(showUnnamed ? "按距离由近到远" : "展开查看")
                    .font(Theme.text(10.5))
                    .foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, 14)
            .frame(height: foldRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 系统原生分段切换器：macOS 26/27 自动呈现清晰锐利的液态玻璃滑块，避免小胶囊透镜折射导致中文发糊
    private var liquidFilterSwitch: some View {
        Picker("", selection: Binding(
            get: { model.wearableOnly },
            set: { model.setWearableOnly($0) }
        )) {
            Text("随身").tag(true)
            Text("全部").tag(false)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .frame(width: 108)
        .focusEffectDisabled()
        .help("随身显示手机、手表和手环。全部也显示外设与未分类设备。")
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            liquidFilterSwitch

            if model.hiddenDeviceCount > 0 {
                Text("\(model.hiddenDeviceCount) 台已隐藏")
                    .font(Theme.text(11).monospacedDigit())
                    .foregroundStyle(Theme.ink3)
            }

            Spacer(minLength: 4)

            let monitor = PresenceMonitor.shared
            LiquidGlassContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        if monitor.identifyingNames { monitor.stopIdentifyingNames() }
                        else { monitor.identifyNames() }
                        model.refresh()
                    } label: {
                        Text(monitor.identifyingNames ? "停止识别" : "识别名称")
                            .font(Theme.text(11, .medium))
                    }
                    .controlSize(.small)
                    .liquidGlassButton(prominent: monitor.identifyingNames)
                    .focusEffectDisabled()
                    .disabled(!model.bluetoothOn)
                    .help("查找可发现的经典蓝牙设备，并补全可识别的 BLE 名称")

                    Button { model.rescan() } label: {
                        Label("重扫", systemImage: "arrow.clockwise")
                            .font(Theme.text(11, .medium))
                    }
                    .controlSize(.small)
                    .liquidGlassButton()
                    .focusEffectDisabled()
                    .disabled(!model.bluetoothOn)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var emptyState: some View {
        let title = model.bluetoothStatusText ?? (model.hiddenDeviceCount > 0
            ? "尚未识别到随身设备" : "等待附近设备")
        return VStack(spacing: 8) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(model.bluetoothOn ? Theme.signal : Theme.ink3)
                .frame(width: 40, height: 40)
                .liquidGlassCircle(tint: model.bluetoothOn ? Theme.signal.opacity(0.18) : nil, interactive: true, clear: true)
                .accessibilityHidden(true)
            Text(title)
                .font(Theme.text(12.5, .semibold))
                .foregroundStyle(Theme.ink)
            if model.bluetoothState == .unauthorized {
                emptyHint("在「系统设置 → 隐私与安全性 → 蓝牙」允许 NearbyPass。")
            } else if model.hiddenDeviceCount > 0 && model.bluetoothOn {
                emptyHint("安卓手机先在「系统设置 → 蓝牙」配对会自动出现；也可切到「全部」查看其他设备。")
            } else if model.bluetoothOn {
                emptyHint("把手机或手环靠近 Mac；安卓手机先在「系统设置 → 蓝牙」配对会自动显示。")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(Theme.text(11))
            .foregroundStyle(Theme.ink3)
            .multilineTextAlignment(.center)
    }

    private func deviceSymbol(_ device: DeviceVM) -> String {
        let lower = device.name.lowercased()
        if lower.contains("watch") || lower.contains("band") || lower.contains("手表") || lower.contains("手环") {
            return "applewatch"
        }
        if lower.contains("airpods") || lower.contains("buds") || lower.contains("headphone")
            || lower.contains("headset") || lower.contains("耳机") {
            return "airpodspro"
        }
        if lower.contains("mouse") || lower.contains("鼠标") {
            return "magicmouse"
        }
        if lower.contains("keyboard") || lower.contains("键盘") {
            return "keyboard"
        }
        if device.kind == .peripheral { return "headphones" }
        if device.kind == .appliance { return "house" }
        if device.isClassic || device.kind == .wearable { return "iphone.gen3" }
        return "dot.radiowaves.left.and.right"
    }

    private func deviceRow(_ device: DeviceVM) -> some View {
        let hovered = hoveredID == device.id
        return HStack(spacing: 6) {
            Button { model.toggleTrust(device.id) } label: {
                CheckCircle(on: device.trusted)
                    .frame(width: 38, height: rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel((device.trusted ? "取消信任 " : "信任 ") + device.name + (device.isClassic ? "（经典蓝牙）" : ""))
            .help(device.trusted ? "从在场判断中移除" : "将这台设备加入在场判断")

            Image(systemName: deviceSymbol(device))
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(device.primary ? Theme.signal : (device.trusted ? Theme.ink : Theme.ink2))
                .frame(width: 28, height: 28)
                .background(
                    (device.primary ? Theme.signalSoft : Color.primary.opacity(0.06)),
                    in: RoundedRectangle(cornerRadius: OSCorners.current.badge, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(Theme.text(12.5, device.primary ? .semibold : .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .onTapGesture(count: 2) { onRename?(device) }
                if device.isClassic {
                    let prefix = device.primary
                        ? "解锁主设备 · 经典蓝牙 · "
                        : (device.classicPaired ? "已配对 · 经典蓝牙 · " : "经典蓝牙 · ")
                    Text(prefix + device.id.suffix(5))
                        .font(Theme.text(10.5))
                        .foregroundStyle(device.primary ? Theme.signal : Theme.ink3)
                } else if device.resolving {
                    Text("正在读取设备名称…")
                        .font(Theme.text(10.5))
                        .foregroundStyle(Theme.ink3)
                } else if device.primary || !device.kind.isPresenceCapable {
                    Text(device.primary ? "解锁主设备" : device.kind.badge)
                        .font(Theme.text(10.5))
                        .foregroundStyle(device.primary ? Theme.signal : Theme.ink3)
                }
            }
            .padding(.leading, 2)

            Spacer(minLength: 8)

            if let onRename {
                Button { onRename(device) } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink2)
                        .frame(width: 30, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovered ? 0.9 : 0.35)
                .accessibilityLabel("重命名 \(device.name)")
                .help("重命名")
            }

            if device.isClassic {
                if device.rssi != nil {
                    signalReading(device)
                } else {
                    let label = device.classicConnected
                        ? "已连接"
                        : (device.trusted ? (device.classicState ?? .pending).rawValue : (device.classicPaired ? "已配对" : "可选"))
                    Text(label)
                        .font(Theme.text(11.5, .medium))
                        .foregroundStyle((device.classicConnected || device.classicState == .reachable) ? Theme.present : Theme.ink3)
                        .frame(minWidth: 78, alignment: .trailing)
                }
                if device.canBePrimary {
                    Button { model.setPrimary(device.id) } label: {
                        StarMark(on: device.primary)
                            .frame(width: 36, height: rowHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(device.primary ? "\(device.name) 是主设备" : "将 \(device.name) 设为主设备")
                    .help(device.primary ? "这台已配对设备可以触发自动解锁" : "设为触发自动解锁的主设备（连上后按信号强度判断）")
                } else {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink3)
                        .frame(width: 36)
                        .help("未配对的经典蓝牙用于判断在场和离开锁屏；在系统设置中配对后可测信号并设为解锁主设备。")
                }
            } else {
                signalReading(device)
                Button { model.setPrimary(device.id) } label: {
                    StarMark(on: device.primary)
                        .frame(width: 36, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(device.primary ? "\(device.name) 是主设备" : "将 \(device.name) 设为主设备")
                .help(device.primary ? "这台设备可以触发自动解锁" : "设为触发自动解锁的主设备")
            }
        }
        .padding(.horizontal, 6)
        .background(
            device.primary
                ? Theme.signalSoft.opacity(hovered ? 0.90 : 0.65)
                : (hovered ? Theme.surfaceHover : Color.clear)
        )
        .onHover { isHovering in
            hoveredID = isHovering ? device.id : (hoveredID == device.id ? nil : hoveredID)
        }
    }

    private func signalReading(_ device: DeviceVM) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 5) {
                MiniBars(dbm: device.rssi, active: device.hasRecentBroadcast, height: 10)
                Text(device.rssi.map { "\($0) dBm" } ?? "—")
                    .font(Theme.mono(11.5, .medium))
                    .monospacedDigit()
            }
            .foregroundStyle(device.hasRecentBroadcast ? Theme.ink : Theme.ink3)
            Text(device.broadcastAgeText)
                .font(Theme.text(10).monospacedDigit())
                .foregroundStyle(device.classicConnected ? Theme.present : Theme.ink3)
        }
        .frame(minWidth: 78, alignment: .trailing)
        .help(device.isClassic ? "经典蓝牙连接信号强度与状态" : "信号强度和上次收到 BLE 广播的时间")
    }
}
