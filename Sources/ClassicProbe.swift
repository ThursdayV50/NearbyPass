// ClassicProbe.swift — 经典蓝牙定向在场探测与自动重连
//
// 替代 IOBluetoothDeviceInquiry 轮询（安卓离开蓝牙设置页或息屏后就会关闭 Inquiry Scan，永远扫不到）：
//   1. 已配对设备（参考 UnlockerX + BluetoothConnector）：
//      异步调用 openConnection(_:withPageTimeout:authenticationRequired:false) 建立基带 ACL 连接，
//      连上后即可每秒读取 rawRSSI()（真实 dBm）；且如小米等机型在保持 ACL 连接期间还会持续发 BLE 广播。
//   2. 未配对设备或拒绝裸 ACL 的设备（参考 andrewjfreyer/monitor）：
//      异步调用 remoteNameRequest(_:withPageTimeout:) 走 Page Scan 定向寻呼，
//      不弹配对框，手机息屏锁屏也能响应。
import Foundation
import IOBluetooth

final class ClassicProbe: NSObject, IOBluetoothDeviceAsyncCallbacks {

    enum Outcome {
        case connected(rssi: Int?)
        case reachable
        case missed
        case interrupted
    }

    private enum Mode {
        case openConnection
        case nameRequest(fallbackFromOpen: Bool)
    }

    private struct ActiveProbe {
        let token = UUID()
        let id: String
        let address: String
        let device: IOBluetoothDevice
        let mode: Mode
        let startedAt: TimeInterval
    }

    var onResult: ((String, Outcome) -> Void)?

    private var queue: [String] = []
    private var active: ActiveProbe?
    private var safetyTimer: Timer?
    /// 对拒绝裸 ACL 连接但响应 remoteNameRequest 的已配对设备做短暂冷却，避免高频重试建连
    private var openCooldownUntil: [String: TimeInterval] = [:]

    var isBusy: Bool { active != nil || !queue.isEmpty }

    /// 读取已连接经典蓝牙设备的真实 dBm（未连接或芯片不支持时返回 nil）
    static func liveRawRSSI(_ device: IOBluetoothDevice) -> Int? {
        guard device.isConnected() else { return nil }
        return ClassicSignal.validRSSI(Int(device.rawRSSI()))
    }

    /// 按顺序异步探测一批当前未连接的经典蓝牙设备（id 形如 classic:AA-BB-CC-DD-EE-FF）
    func probe(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for id in ids.sorted() {
            if active?.id == id || queue.contains(id) { continue }
            queue.append(id)
        }
        if active == nil {
            startNext()
        }
    }

    /// 取消当前与排队中的探测（蓝牙关闭、Mac 睡眠或手动 Inquiry 开始时调用）
    func cancelAll() {
        safetyTimer?.invalidate()
        safetyTimer = nil
        let pendingIDs = (active.map { [$0.id] } ?? []) + queue
        active = nil
        queue.removeAll()
        for id in pendingIDs {
            onResult?(id, .interrupted)
        }
    }

    private func startNext() {
        safetyTimer?.invalidate()
        safetyTimer = nil
        active = nil

        while !queue.isEmpty {
            let id = queue.removeFirst()
            let addr = ClassicObservation.address(id)
            guard let device = ClassicNameLookup.resolveDevice(address: addr) else {
                onResult?(id, .interrupted)
                continue
            }
            if device.isConnected() {
                openCooldownUntil.removeValue(forKey: addr)
                onResult?(id, .connected(rssi: Self.liveRawRSSI(device)))
                continue
            }

            let now = ClassicObservation.now
            let inCooldown = (openCooldownUntil[addr] ?? 0) > now
            if device.isPaired() && !inCooldown {
                if beginOpenConnection(id: id, address: addr, device: device, at: now) {
                    return
                }
            } else {
                if beginNameRequest(id: id, address: addr, device: device, fallbackFromOpen: false, at: now) {
                    return
                }
            }
        }
    }

    private func beginOpenConnection(id: String, address: String, device: IOBluetoothDevice, at now: TimeInterval) -> Bool {
        let probe = ActiveProbe(id: id, address: address, device: device, mode: .openConnection, startedAt: now)
        active = probe
        let code = device.openConnection(
            self,
            withPageTimeout: BluetoothHCIPageTimeout(ClassicProbePolicy.pageTimeoutSlots),
            authenticationRequired: false
        )
        if code == kIOReturnSuccess {
            if active?.token == probe.token {
                armSafetyTimer(for: probe.token)
            }
            return active != nil
        }
        if active?.token == probe.token { active = nil }
        // macOS 10.7+ 若连接已存在可能返回非 0，需额外检查 isConnected()
        if device.isConnected() {
            openCooldownUntil.removeValue(forKey: address)
            onResult?(id, .connected(rssi: Self.liveRawRSSI(device)))
            return false
        }
        // 建连命令无法立即发起时降级到 remoteNameRequest
        return beginNameRequest(id: id, address: address, device: device, fallbackFromOpen: true, at: now)
    }

    private func beginNameRequest(
        id: String,
        address: String,
        device: IOBluetoothDevice,
        fallbackFromOpen: Bool,
        at now: TimeInterval
    ) -> Bool {
        let probe = ActiveProbe(
            id: id,
            address: address,
            device: device,
            mode: .nameRequest(fallbackFromOpen: fallbackFromOpen),
            startedAt: now
        )
        active = probe
        let code = device.remoteNameRequest(
            self,
            withPageTimeout: BluetoothHCIPageTimeout(ClassicProbePolicy.pageTimeoutSlots)
        )
        if code == kIOReturnSuccess {
            if active?.token == probe.token {
                armSafetyTimer(for: probe.token)
            }
            return active != nil
        }
        if active?.token == probe.token { active = nil }
        if device.isConnected() {
            onResult?(id, .connected(rssi: Self.liveRawRSSI(device)))
            return false
        }
        onResult?(id, .interrupted)
        return false
    }

    private func armSafetyTimer(for token: UUID) {
        safetyTimer?.invalidate()
        let timer = Timer(timeInterval: ClassicProbePolicy.safetyTimeout, repeats: false) { [weak self] _ in
            guard let self, let current = self.active, current.token == token else { return }
            self.active = nil
            self.safetyTimer = nil
            if current.device.isConnected() {
                self.onResult?(current.id, .connected(rssi: Self.liveRawRSSI(current.device)))
            } else {
                self.onResult?(current.id, .interrupted)
            }
            self.startNext()
        }
        safetyTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func handleConnectionComplete(_ device: IOBluetoothDevice, status: IOReturn) {
        guard let current = active,
              case .openConnection = current.mode,
              matches(current, device) else { return }
        safetyTimer?.invalidate()
        safetyTimer = nil
        active = nil

        let now = ClassicObservation.now
        if status == kIOReturnSuccess || device.isConnected() {
            openCooldownUntil.removeValue(forKey: current.address)
            onResult?(current.id, .connected(rssi: Self.liveRawRSSI(device)))
            startNext()
            return
        }

        let elapsed = max(0, now - current.startedAt)
        if ClassicProbePolicy.shouldFallbackToNameRequest(status: status, elapsed: elapsed) {
            // 设备可能就在附近但拒绝了空 ACL 连接，降级发一次 remoteNameRequest 确认可达性
            if beginNameRequest(
                id: current.id,
                address: current.address,
                device: current.device,
                fallbackFromOpen: true,
                at: now
            ) {
                return
            }
        } else {
            onResult?(current.id, .missed)
        }
        startNext()
    }

    private func handleNameRequestComplete(_ device: IOBluetoothDevice, status: IOReturn) {
        guard let current = active,
              case .nameRequest(let fallbackFromOpen) = current.mode,
              matches(current, device) else { return }
        safetyTimer?.invalidate()
        safetyTimer = nil
        active = nil

        if status == kIOReturnSuccess {
            if fallbackFromOpen {
                openCooldownUntil[current.address] = ClassicObservation.now + ClassicProbePolicy.openConnectionCooldown
            }
            if device.isConnected() {
                onResult?(current.id, .connected(rssi: Self.liveRawRSSI(device)))
            } else {
                onResult?(current.id, .reachable)
            }
        } else if device.isConnected() {
            onResult?(current.id, .connected(rssi: Self.liveRawRSSI(device)))
        } else {
            onResult?(current.id, .missed)
        }
        startNext()
    }

    private func matches(_ probe: ActiveProbe, _ device: IOBluetoothDevice) -> Bool {
        if device === probe.device { return true }
        guard let addr = device.addressString else { return false }
        return ClassicObservation.normalizeAddress(addr) == probe.address
    }

    // MARK: - IOBluetoothDeviceAsyncCallbacks

    @objc func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        guard let device else { return }
        if Thread.isMainThread {
            handleConnectionComplete(device, status: status)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.handleConnectionComplete(device, status: status)
            }
        }
    }

    @objc func remoteNameRequestComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        guard let device else { return }
        if Thread.isMainThread {
            handleNameRequestComplete(device, status: status)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.handleNameRequestComplete(device, status: status)
            }
        }
    }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {}
}
