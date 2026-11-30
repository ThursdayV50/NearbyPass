import Combine
import Foundation
import IOBluetooth

/// One user-initiated inquiry, on the main run loop. Results correspond to this scan only.
final class ClassicNameLookup: NSObject, ObservableObject, IOBluetoothDeviceInquiryDelegate {
    struct Result: Identifiable {
        let id: String      // Classic address, scoped to this inquiry; never a CBPeripheral identifier.
        let name: String
    }

    @Published private(set) var devices: [Result] = []
    @Published private(set) var status: String?
    private var inquiry: IOBluetoothDeviceInquiry?
    private var deadline: Timer?
    var isSearching: Bool { inquiry != nil }

    static func name(for addresses: Set<String>, in devices: [Result]) -> String? {
        guard addresses.count == 1, let address = addresses.first else { return nil }
        return devices.first { $0.id == address }?.name
    }

    func start() {
        guard inquiry == nil else { return }
        devices = []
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

    func reset() {
        end(nil, stop: true)
        devices = []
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

    private func record(_ device: IOBluetoothDevice) {
        guard let address = device.addressString, let name = device.name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return }
        let result = Result(id: address.replacingOccurrences(of: ":", with: "-").uppercased(), name: name)
        if let index = devices.firstIndex(where: { $0.id == result.id }) {
            devices[index] = result
        } else {
            devices.append(result)
        }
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
        let message: String
        if error != kIOReturnSuccess || aborted {
            message = "查询中断（\(error)），可以重新查询。"
        } else if devices.isEmpty {
            message = "没有读到名称。请打开手机的蓝牙设置页，再试一次。"
        } else {
            message = "请选择要对照的手机名称。"
        }
        end(message, stop: false)
    }
}
