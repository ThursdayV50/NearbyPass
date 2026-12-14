import Combine
import Foundation
import IOBluetooth

/// 管理经典蓝牙设备发现：自动读取系统已配对设备（IOBluetoothDevice.pairedDevices + system_profiler 补全），
/// 并在用户点击「识别设备名称」时发起一次按需 IOBluetoothDeviceInquiry 查找未配对的可发现设备。
final class ClassicNameLookup: NSObject, ObservableObject, IOBluetoothDeviceInquiryDelegate {
    struct Result: Identifiable, Equatable {
        let id: String      // Normalized classic Bluetooth address ("XX-XX-XX-XX-XX-XX").
        let name: String
        var isPhone = false
        var paired = false
        var connected = false
        var majorClass: UInt32? = nil
        var minorType: String? = nil
    }

    @Published private(set) var devices: [Result] = []
    @Published private(set) var status: String?

    private var pairedSnapshot: [Result] = []
    private var profilerSnapshot: [String: Result] = [:]
    private var inquirySnapshot: [Result] = []

    private var inquiry: IOBluetoothDeviceInquiry?
    private var deadline: Timer?
    private var profilerInFlight = false
    private var lastProfilerRefresh: Date = .distantPast
    private let profilerThrottle: TimeInterval = 15

    var onDevicesChanged: (() -> Void)?
    var isSearching: Bool { inquiry != nil }
    var isBusy: Bool { inquiry != nil }

    static func name(for addresses: Set<String>, in devices: [Result]) -> String? {
        guard addresses.count == 1, let address = addresses.first else { return nil }
        return devices.first { $0.id == address }?.name
    }

    /// 优先从 IOBluetoothDevice.pairedDevices() 拿系统已配对实例（参考 BluetoothConnector），
    /// 找不到再回退到 IOBluetoothDevice(addressString:)。
    static func resolveDevice(address: String) -> IOBluetoothDevice? {
        let target = ClassicObservation.normalizeAddress(address)
        if let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] {
            if let match = paired.first(where: {
                guard let addr = $0.addressString else { return false }
                return ClassicObservation.normalizeAddress(addr) == target
            }) {
                return match
            }
        }
        return IOBluetoothDevice(addressString: target)
    }

    /// 判断 system_profiler 的 device_minorType 是否表示手机（排除 Headphones / Earphones / Microphone 等含 "phone" 子串的外设）。
    static func isPhoneMinorType(_ minor: String?) -> Bool {
        guard let lower = minor?.lowercased(), !lower.isEmpty else { return false }
        if lower.contains("headphone") || lower.contains("earphone")
            || lower.contains("microphone") || lower.contains("speakerphone") {
            return false
        }
        return lower.contains("mobilephone") || lower.contains("smartphone")
            || lower.contains("cellular") || lower == "phone"
    }

    /// 解析 `system_profiler SPBluetoothDataType -json` 输出中的已配对/已连接设备。
    static func parseSystemProfilerJSON(_ data: Data) -> [Result] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = obj["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var results: [Result] = []
        for entry in entries {
            for (key, connected) in [("device_connected", true), ("device_not_connected", false)] {
                guard let list = entry[key] as? [[String: Any]] else { continue }
                for item in list {
                    for (rawName, rawProps) in item {
                        guard let props = rawProps as? [String: Any],
                              let rawAddr = props["device_address"] as? String else { continue }
                        let addr = ClassicObservation.normalizeAddress(rawAddr)
                        guard !addr.isEmpty, seen.insert(addr).inserted else { continue }
                        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { continue }
                        let minor = (props["device_minorType"] as? String)?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let isPhone = Self.isPhoneMinorType(minor)
                        results.append(Result(
                            id: addr,
                            name: name,
                            isPhone: isPhone,
                            paired: true,
                            connected: connected,
                            majorClass: nil,
                            minorType: minor?.isEmpty == false ? minor : nil
                        ))
                    }
                }
            }
        }
        return results
    }

    func device(forID id: String) -> Result? {
        let addr = ClassicObservation.isClassic(id) ? ClassicObservation.address(id) : id
        let norm = ClassicObservation.normalizeAddress(addr)
        return devices.first { $0.id == norm }
    }

    /// 刷新系统已配对的经典蓝牙设备（同步读 IOBluetoothDevice.pairedDevices，可选后台异步补全 system_profiler 信息）。
    func refreshPairedDevices(includeSystemProfiler: Bool = false) {
        let rawPaired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        var next: [Result] = []
        var seen = Set<String>()
        for device in rawPaired {
            guard let rawAddr = device.addressString else { continue }
            let addr = ClassicObservation.normalizeAddress(rawAddr)
            guard !addr.isEmpty, seen.insert(addr).inserted else { continue }
            let trimmedName = device.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallbackName = profilerSnapshot[addr]?.name ?? ""
            let name = trimmedName.isEmpty ? (fallbackName.isEmpty ? addr : fallbackName) : trimmedName
            let major = UInt32(device.deviceClassMajor)
            let isPhone = major == UInt32(kBluetoothDeviceClassMajorPhone)
            next.append(Result(
                id: addr,
                name: name,
                isPhone: isPhone,
                paired: true,
                connected: device.isConnected(),
                majorClass: major == 0 ? nil : major,
                minorType: profilerSnapshot[addr]?.minorType
            ))
        }
        pairedSnapshot = next
        rebuildDevices()

        if includeSystemProfiler {
            refreshSystemProfilerIfNeeded()
        }
    }

    private func refreshSystemProfilerIfNeeded(force: Bool = false) {
        let now = Date()
        guard !profilerInFlight, force || now.timeIntervalSince(lastProfilerRefresh) >= profilerThrottle else { return }
        profilerInFlight = true
        lastProfilerRefresh = now
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            p.arguments = ["SPBluetoothDataType", "-json"]
            let out = Pipe()
            let err = Pipe()
            p.standardOutput = out
            p.standardError = err
            var parsed: [Result] = []
            do {
                try p.run()
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    parsed = Self.parseSystemProfilerJSON(data)
                }
            } catch {
                parsed = []
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.profilerInFlight = false
                if !parsed.isEmpty {
                    self.profilerSnapshot = Dictionary(uniqueKeysWithValues: parsed.map { ($0.id, $0) })
                    self.refreshPairedDevices(includeSystemProfiler: false)
                }
            }
        }
    }

    private func rebuildDevices() {
        var byAddr: [String: Result] = [:]
        var order: [String] = []

        func merge(_ incoming: Result) {
            if var existing = byAddr[incoming.id] {
                let incomingHasRealName = !incoming.name.isEmpty && incoming.name != incoming.id
                let existingHasRealName = !existing.name.isEmpty && existing.name != existing.id
                if incomingHasRealName && !existingHasRealName {
                    existing = Result(
                        id: existing.id,
                        name: incoming.name,
                        isPhone: existing.isPhone || incoming.isPhone,
                        paired: existing.paired || incoming.paired,
                        connected: existing.connected || incoming.connected,
                        majorClass: existing.majorClass ?? incoming.majorClass,
                        minorType: existing.minorType ?? incoming.minorType
                    )
                } else {
                    existing.isPhone = existing.isPhone || incoming.isPhone
                    existing.paired = existing.paired || incoming.paired
                    existing.connected = existing.connected || incoming.connected
                    if existing.majorClass == nil { existing.majorClass = incoming.majorClass }
                    if existing.minorType == nil { existing.minorType = incoming.minorType }
                }
                byAddr[incoming.id] = existing
            } else {
                byAddr[incoming.id] = incoming
                order.append(incoming.id)
            }
        }

        // 1. 实时 IOBluetooth pairedDevices 最权威（连接状态最准）
        for item in pairedSnapshot { merge(item) }
        // 2. system_profiler 补充 minorType 与缺失设备名
        for item in profilerSnapshot.values.sorted(by: { $0.id < $1.id }) { merge(item) }
        // 3. 手动 Inquiry 扫到的未配对可发现设备
        for item in inquirySnapshot { merge(item) }

        let merged = order.compactMap { byAddr[$0] }
        if merged != devices {
            devices = merged
            onDevicesChanged?()
        }
    }

    func start() {
        guard inquiry == nil else { return }
        inquirySnapshot = []
        refreshPairedDevices(includeSystemProfiler: true)
        let scan = IOBluetoothDeviceInquiry()
        scan.delegate = self
        scan.inquiryLength = 8
        scan.updateNewDeviceNames = true
        inquiry = scan
        status = "正在查找可被发现的经典蓝牙设备…"
        let code = scan.start()
        guard code == kIOReturnSuccess else {
            end("经典蓝牙查询未能启动（\(code)），请稍后重试。", stop: false)
            return
        }
        // inquiryLength covers discovery only. Name requests and system throttling can take longer.
        let timer = Timer(timeInterval: 30, repeats: false) { [weak self, weak scan] _ in
            guard let self, let scan, self.inquiry === scan else { return }
            self.end("查询已超时，已保留本次读到的名称。", stop: true)
        }
        deadline = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func reset(keepNames: Bool = false) {
        end(nil, stop: true)
        if !keepNames {
            inquirySnapshot = []
            refreshPairedDevices(includeSystemProfiler: true)
        }
    }

    private func end(_ message: String?, stop: Bool) {
        deadline?.invalidate()
        deadline = nil
        let scan = inquiry
        inquiry = nil
        scan?.delegate = nil
        if stop { _ = scan?.stop() }
        status = message
    }

    func deviceInquiryStarted(_ sender: IOBluetoothDeviceInquiry!) {}

    private func record(_ device: IOBluetoothDevice) {
        guard let rawAddr = device.addressString,
              let name = device.name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return }
        let addr = ClassicObservation.normalizeAddress(rawAddr)
        let major = UInt32(device.deviceClassMajor)
        let result = Result(
            id: addr,
            name: name,
            isPhone: major == UInt32(kBluetoothDeviceClassMajorPhone),
            paired: device.isPaired(),
            connected: device.isConnected(),
            majorClass: major == 0 ? nil : major,
            minorType: profilerSnapshot[addr]?.minorType
        )
        if let index = inquirySnapshot.firstIndex(where: { $0.id == result.id }) {
            inquirySnapshot[index] = result
        } else {
            inquirySnapshot.append(result)
        }
        rebuildDevices()
    }

    func deviceInquiryDeviceFound(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) {
        guard sender === inquiry, let device else { return }
        record(device)
    }

    func deviceInquiryDeviceNameUpdated(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!,
                                        devicesRemaining: UInt32) {
        guard sender === inquiry, let device else { return }
        record(device)
    }

    func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) {
        guard let sender, sender === inquiry else { return }
        for case let device as IOBluetoothDevice in sender.foundDevices() ?? [] { record(device) }
        refreshPairedDevices(includeSystemProfiler: false)
        let message: String
        if error != kIOReturnSuccess || aborted {
            message = "查询中断（\(error)），可以重新查询。"
        } else if devices.isEmpty {
            message = "没有发现经典蓝牙设备。请先在系统设置中配对手机，或打开手机蓝牙设置页后重试。"
        } else {
            message = "可直接勾选经典蓝牙设备；已配对手机连上后可测信号强度。"
        }
        end(message, stop: false)
    }
}
