import Foundation

/// Represents the lifecycle state of a Bluetooth RFCOMM connection to Galaxy Buds3 Pro.
public enum ConnectionState: Sendable, Equatable {
    case disconnected
    case discovering
    case connecting(deviceName: String?)
    case connected(deviceName: String)
    case reconnecting(attempt: Int, maxAttempts: Int)
    case failed(reason: String)

    public var isConnected: Bool {
        if case .connected = self {
            return true
        }
        return false
    }

    public var displayLabel: String {
        switch self {
        case .disconnected:
            return "Disconnected"
        case .discovering:
            return "Searching…"
        case .connecting(let name):
            if let name, !name.isEmpty {
                return "Connecting to \(name)…"
            }
            return "Connecting…"
        case .connected(let name):
            return "Connected to \(name)"
        case .reconnecting(let attempt, let maxAttempts):
            return "Reconnecting (\(attempt)/\(maxAttempts))…"
        case .failed(let reason):
            return "Connection failed: \(reason)"
        }
    }
}
