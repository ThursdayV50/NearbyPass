import AppKit
import Combine
import CoreBluetooth

// CoreBluetooth (queue: nil), the action timers and the UI all use the main run loop.
final class BroadcastTest: ObservableObject {
    static let shared = BroadcastTest()
    private(set) var trial: BroadcastTrial?
    var classicLookup: ClassicNameLookup { PresenceMonitor.shared.classicLookup }
    private var activity: NSObjectProtocol?
    var isRunning: Bool { trial?.isRunning == true }
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func clearFinished() {
        guard let trial, !trial.isRunning else { return }
        objectWillChange.send()
        self.trial = nil
    }

    func start() -> String? {
        guard !isRunning else { return nil }
        guard PresenceMonitor.shared.bluetoothState == .poweredOn else {
            return "请先打开 Mac 蓝牙，并允许 NearbyPass 扫描附近设备。"
        }
        guard !AutoLockHandler.shared.busy, !AutoUnlockHandler.shared.busy,
              !AuthDialogHandler.shared.busy else { return "请等当前自动操作结束后再开始检测。" }

        ConfirmPanel.shared.close()
        objectWillChange.send()
        trial = BroadcastTrial(date: Date(), time: Self.now)
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled],
                                                         reason: "检测手机息屏期间的蓝牙广播")
        return nil
    }

    func useClassicName(_ name: String?) {
        objectWillChange.send()
        trial?.useClassicName(name)
    }

    func select(_ device: DeviceReading) {
        objectWillChange.send()
        PresenceMonitor.shared.stopIdentifyingNames(keepClassicNames: true)
        trial?.select(id: device.id, name: PresenceMonitor.shared.displayName(device.id), at: Self.now)
    }

    func selectClassic(_ device: ClassicNameLookup.Result) {
        guard isRunning, trial?.current.phase == .discovery else { return }
        objectWillChange.send()
        PresenceMonitor.shared.stopIdentifyingNames(keepClassicNames: true)
        trial?.select(id: ClassicObservation.deviceID(device.id), name: device.name, classic: true, at: Self.now)
        PresenceMonitor.shared.syncClassicTargets()
    }

    func mark(_ phase: BroadcastTrial.Phase) {
        objectWillChange.send()
        trial?.mark(phase, at: Self.now)
    }

    func receive(id: String) {
        guard isRunning, trial?.targetID == id else { return }
        trial?.receive(id: id, at: Self.now)
    }

    func finish(_ reason: String) {
        guard isRunning else { return }
        objectWillChange.send()
        PresenceMonitor.shared.stopIdentifyingNames(keepClassicNames: true)
        trial?.finish(reason, at: Self.now)
        PresenceMonitor.shared.syncClassicTargets()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}
