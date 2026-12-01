import Foundation

/// Persisted smart automation, reconnection, startup, and optional local history settings (`REQ-011`).
public struct AutomationPreferences: Sendable, Equatable, Codable {
    public let autoConnectOnLaunch: Bool
    public let autoReconnectOnDrop: Bool
    public let maxReconnectRetries: Int
    public let reconnectBaseDelaySeconds: Double
    public let statusRefreshIntervalSeconds: Int
    public let launchAtLoginEnabled: Bool
    public let preferredDeviceAddress: String?
    public let historyEnabled: Bool
    public let maxHistoryEntries: Int

    public init(
        autoConnectOnLaunch: Bool = true,
        autoReconnectOnDrop: Bool = true,
        maxReconnectRetries: Int = 2,
        reconnectBaseDelaySeconds: Double = 1.5,
        statusRefreshIntervalSeconds: Int = 120,
        launchAtLoginEnabled: Bool = false,
        preferredDeviceAddress: String? = nil,
        historyEnabled: Bool = true,
        maxHistoryEntries: Int = 500
    ) {
        self.autoConnectOnLaunch = autoConnectOnLaunch
        self.autoReconnectOnDrop = autoReconnectOnDrop
        self.maxReconnectRetries = min(max(maxReconnectRetries, 0), 10)
        self.reconnectBaseDelaySeconds = min(max(reconnectBaseDelaySeconds, 0.5), 10.0)
        self.statusRefreshIntervalSeconds = min(max(statusRefreshIntervalSeconds, 30), 600)
        self.launchAtLoginEnabled = launchAtLoginEnabled
        self.preferredDeviceAddress = preferredDeviceAddress?.isEmpty == true ? nil : preferredDeviceAddress
        self.historyEnabled = historyEnabled
        self.maxHistoryEntries = min(max(maxHistoryEntries, 50), 1000)
    }

    public static let `default` = AutomationPreferences()

    /// Converts user automation preferences into a `ConnectionPolicy` for `BluetoothConnection` / `BluetoothManager`.
    public func makeConnectionPolicy(attemptTimeout: Duration = .seconds(35)) -> ConnectionPolicy {
        let retries = autoReconnectOnDrop ? maxReconnectRetries : 0
        let delayMs = Int((reconnectBaseDelaySeconds * 1000).rounded())
        return ConnectionPolicy(
            attemptTimeout: attemptTimeout,
            maxRetryAttempts: retries,
            retryBaseDelay: .milliseconds(delayMs)
        )
    }
}

/// Represents the real `SMAppService.mainApp` registration state (`REQ-011`).
public enum LaunchAtLoginState: Sendable, Equatable {
    case enabled
    case disabled
    case requiresApproval
    case requiresAppBundle
    case unavailable(String)

    public var isEnabled: Bool {
        self == .enabled
    }

    public var displayLabel: String {
        switch self {
        case .enabled:
            return "Enabled"
        case .disabled:
            return "Disabled"
        case .requiresApproval:
            return "Requires approval in System Settings → General → Login Items"
        case .requiresAppBundle:
            return "Available when launched from BudsBar.app"
        case .unavailable(let reason):
            return "Unavailable: \(reason)"
        }
    }
}

/// Minimal local battery & connection history event types (`REQ-011`).
public enum BatteryHistoryEventKind: String, Sendable, Equatable, Codable {
    case connected
    case disconnected
    case batterySnapshot
    case lowBattery
}

/// Minimal local history record. Deliberately omits Bluetooth MAC addresses and serial numbers (`REQ-012`).
public struct BatteryHistoryRecord: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let event: BatteryHistoryEventKind
    public let leftBatteryPercent: Int?
    public let rightBatteryPercent: Int?
    public let caseBatteryPercent: Int?
    public let connectionDurationSeconds: TimeInterval?
    public let firmwareVersion: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        event: BatteryHistoryEventKind,
        leftBatteryPercent: Int? = nil,
        rightBatteryPercent: Int? = nil,
        caseBatteryPercent: Int? = nil,
        connectionDurationSeconds: TimeInterval? = nil,
        firmwareVersion: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.event = event
        self.leftBatteryPercent = leftBatteryPercent
        self.rightBatteryPercent = rightBatteryPercent
        self.caseBatteryPercent = caseBatteryPercent
        self.connectionDurationSeconds = connectionDurationSeconds
        self.firmwareVersion = firmwareVersion
    }
}

/// Compact summary shown in Settings Section 6 (`Connection & Automation`).
public struct BatteryHistorySummary: Sendable, Equatable {
    public let totalRecords: Int
    public let lastConnectionDate: Date?
    public let lastSessionDurationSeconds: TimeInterval?
    public let lowBatteryEventCount: Int
    public let lastFirmwareVersion: String?

    public init(
        totalRecords: Int = 0,
        lastConnectionDate: Date? = nil,
        lastSessionDurationSeconds: TimeInterval? = nil,
        lowBatteryEventCount: Int = 0,
        lastFirmwareVersion: String? = nil
    ) {
        self.totalRecords = totalRecords
        self.lastConnectionDate = lastConnectionDate
        self.lastSessionDurationSeconds = lastSessionDurationSeconds
        self.lowBatteryEventCount = lowBatteryEventCount
        self.lastFirmwareVersion = lastFirmwareVersion
    }

    public static let empty = BatteryHistorySummary()
}
