import Foundation

/// A classic inquiry identifies a radio by its address. It supplies no BLE distance sample.
struct ClassicObservation {
    static let interval: TimeInterval = 30
    private(set) var lastSeen: TimeInterval?
    private var lastMiss: TimeInterval?
    private var misses = 0

    enum State: String {
        case reachable = "可达"
        case pending = "待确认"
        case missing = "持续未发现"
    }

    mutating func receive(at time: TimeInterval) {
        lastSeen = time
        misses = 0
        lastMiss = nil
    }

    mutating func completeWithoutResponse(at time: TimeInterval) {
        guard lastSeen != nil else { return }
        if let lastMiss, time - lastMiss > Self.interval * 2 { misses = 0 }
        misses += 1
        lastMiss = time
    }

    mutating func interrupt() {
        misses = 0
        lastMiss = nil
    }

    func state(at time: TimeInterval) -> State {
        guard let lastSeen else { return .pending }
        if misses == 0 && time - lastSeen < Self.interval + 15 { return .reachable }
        if misses >= 3, time - lastSeen >= Self.interval * 2,
           let lastMiss, time - lastMiss < Self.interval * 2 { return .missing }
        return .pending
    }

    static func deviceID(_ address: String) -> String { "classic:" + address }
    static func isClassic(_ id: String) -> Bool { id.hasPrefix("classic:") }
    static func address(_ id: String) -> String { String(id.dropFirst("classic:".count)) }
}
