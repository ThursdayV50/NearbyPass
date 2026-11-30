import Combine
import Foundation
import IOBluetooth

/// Serializes manual discovery and periodic presence inquiries on the main run loop.
final class ClassicNameLookup: NSObject, ObservableObject, IOBluetoothDeviceInquiryDelegate {
    struct Result: Identifiable {
        let id: String      // Normalized classic Bluetooth address.
        let name: String
        var isPhone = false
    }

    @Published private(set) var devices: [Result] = []
    @Published private(set) var status: String?
    private var inquiry: IOBluetoothDeviceInquiry?
    private var deadline: Timer?
    private var watchIDs: Set<String>?
    private var seen: Set<String> = []
    private var started = false
    var onResponse: ((String) -> Void)?
    var onWatchEnd: ((Set<String>, Bool) -> Void)?
    var isSearching: Bool { inquiry != nil && watchIDs == nil }
    var isBusy: Bool { inquiry != nil }

    func stopWatching() {
        if watchIDs != nil { end(nil, stop: true) }
    }

    static func name(for addresses: Set<String>, in devices: [Result]) -> String? {
        guard addresses.count == 1, let address = addresses.first else { return nil }
        return devices.first { $0.id == address }?.name
    }

    func start(watching ids: Set<String>? = nil) {
        if ids == nil { stopWatching() }
        guard inquiry == nil else { return }
        watchIDs = ids
        seen = []
        started = false
        if ids == nil { devices = [] }
        let scan = IOBluetoothDeviceInquiry()
        scan.delegate = self
        scan.inquiryLength = 8
        scan.updateNewDeviceNames = ids == nil
        inquiry = scan
        if ids == nil { status = "正在查找可被发现的经典蓝牙设备…" }
        let code = scan.start()
        guard code == kIOReturnSuccess else {
            if let ids { onWatchEnd?(ids, false) }
            end("经典蓝牙查询未能启动（\(code)），请稍后重试。", stop: false)
            return
        }
        // inquiryLength covers discovery only. Name requests and system throttling can take longer.
        let timer = Timer(timeInterval: 30, repeats: false) { [weak self, weak scan] _ in
            guard let self, let scan, self.inquiry === scan else { return }
            let missed = self.watchIDs?.subtracting(self.seen)
            self.end("查询已超时，已保留本次读到的名称。", stop: true)
            if let missed { self.onWatchEnd?(missed, false) }
        }
        deadline = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func reset(keepNames: Bool = false) {
        end(nil, stop: true)
        if !keepNames { devices = [] }
    }

    private func end(_ message: String?, stop: Bool) {
        deadline?.invalidate()
        deadline = nil
        let scan = inquiry
        inquiry = nil
        let watching = watchIDs != nil
        watchIDs = nil
        scan?.delegate = nil
        if stop { _ = scan?.stop() }
        if !watching { status = message }
    }

    func noteConnected(_ id: String) {
        // A link observed during this inquiry also rules out a miss for this round.
        if watchIDs?.contains(id) == true { seen.insert(id) }
    }

    func deviceInquiryStarted(_ sender: IOBluetoothDeviceInquiry!) {
        if sender === inquiry { started = true }
    }

    private func record(_ device: IOBluetoothDevice) {
        guard let address = device.addressString, let name = device.name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return }
        let result = Result(id: address.replacingOccurrences(of: ":", with: "-").uppercased(), name: name,
                            isPhone: device.deviceClassMajor == kBluetoothDeviceClassMajorPhone)
        if let index = devices.firstIndex(where: { $0.id == result.id }) {
            devices[index] = result
        } else {
            devices.append(result)
        }
    }

    func deviceInquiryDeviceFound(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) {
        guard sender === inquiry, let device else { return }
        if let address = device.addressString {
            let id = ClassicObservation.deviceID(address.replacingOccurrences(of: ":", with: "-").uppercased())
            if seen.insert(id).inserted { onResponse?(id) }
        }
        if watchIDs == nil { record(device) }
    }

    func deviceInquiryDeviceNameUpdated(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!,
                                        devicesRemaining: UInt32) {
        guard sender === inquiry, watchIDs == nil, let device else { return }
        record(device)
    }

    func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) {
        guard let sender, sender === inquiry else { return }
        if let ids = watchIDs {
            let valid = started && !aborted && error == kIOReturnSuccess
            let missed = ids.subtracting(seen)
            end(nil, stop: false)
            onWatchEnd?(missed, valid)
            return
        }
        for case let device as IOBluetoothDevice in sender.foundDevices() ?? [] { record(device) }
        let message: String
        if error != kIOReturnSuccess || aborted {
            message = "查询中断（\(error)），可以重新查询。"
        } else if devices.isEmpty {
            message = "没有读到名称。请打开手机的蓝牙设置页，再试一次。"
        } else {
            message = "可直接选择经典蓝牙设备，也可对照 BLE 广播。"
        }
        end(message, stop: false)
    }
}
