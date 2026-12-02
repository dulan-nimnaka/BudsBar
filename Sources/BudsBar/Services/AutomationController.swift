import Foundation

/// Actor coordinating smart automation rules (`REQ-011`):
/// - Selecting previously paired `SM-R630` device for startup auto-connect without continuous scanning,
/// - Tracking connection session durations,
/// - Recording optional local battery/connection/low-battery history when enabled.
public actor AutomationController {
    private let historyStore: BatteryHistoryStore
    private let nowProvider: @Sendable () -> Date

    private var preferences: AutomationPreferences
    private var lowBatteryThresholdPercent: Int
    private var wasConnected: Bool = false
    private var sessionStartDate: Date?
    private var lastRecordedBattery: BatteryTelemetry = .unknown
    private var recordedLowBatteryInSession: Bool = false

    public init(
        preferences: AutomationPreferences = .default,
        historyStore: BatteryHistoryStore = BatteryHistoryStore(),
        lowBatteryThresholdPercent: Int = 20,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.preferences = preferences
        self.historyStore = historyStore
        self.lowBatteryThresholdPercent = min(max(lowBatteryThresholdPercent, 5), 50)
        self.nowProvider = nowProvider
    }

    public func updatePreferences(_ newPreferences: AutomationPreferences) async {
        preferences = newPreferences
        await historyStore.updateMaxEntries(newPreferences.maxHistoryEntries)
    }

    public func updateLowBatteryThreshold(_ threshold: Int) {
        lowBatteryThresholdPercent = min(max(threshold, 5), 50)
    }

    /// Chooses the target `SM-R630` device for startup auto-connect:
    /// prefers `preferredDeviceAddress` if present, otherwise the first paired Galaxy Buds3 Pro.
    public func selectAutoConnectDevice(from pairedDevices: [DiscoveredBluetoothDevice]) -> DiscoveredBluetoothDevice? {
        guard preferences.autoConnectOnLaunch else { return nil }
        let supported = pairedDevices.filter(\.isSupportedBuds3Pro)
        guard !supported.isEmpty else { return nil }

        if let preferred = preferences.preferredDeviceAddress?.lowercased(),
           let match = supported.first(where: { $0.address.lowercased() == preferred }) {
            return match
        }
        return supported.first
    }

    /// Processes immutable `DeviceState` transitions and records optional local history snapshots.
    public func handleStateChange(_ state: DeviceState) async {
        let now = nowProvider()
        let isConnected = state.connectionState.isConnected

        if isConnected && !wasConnected {
            wasConnected = true
            sessionStartDate = now
            lastRecordedBattery = .unknown
            recordedLowBatteryInSession = false

            if preferences.historyEnabled {
                await historyStore.record(
                    BatteryHistoryRecord(
                        timestamp: now,
                        event: .connected,
                        leftBatteryPercent: state.battery.leftPercent.value,
                        rightBatteryPercent: state.battery.rightPercent.value,
                        caseBatteryPercent: state.battery.casePercent.value,
                        firmwareVersion: state.firmwareVersion.value
                    )
                )
            }
        } else if !isConnected && wasConnected {
            wasConnected = false
            let duration = sessionStartDate.map { max(0, now.timeIntervalSince($0)) }
            sessionStartDate = nil
            lastRecordedBattery = .unknown
            recordedLowBatteryInSession = false

            if preferences.historyEnabled {
                await historyStore.record(
                    BatteryHistoryRecord(
                        timestamp: now,
                        event: .disconnected,
                        connectionDurationSeconds: duration,
                        firmwareVersion: state.firmwareVersion.value
                    )
                )
            }
            return
        }

        guard isConnected, preferences.historyEnabled else { return }

        let hasAnyBattery = state.battery.leftPercent.value != nil
            || state.battery.rightPercent.value != nil
            || state.battery.casePercent.value != nil

        if hasAnyBattery && state.battery != lastRecordedBattery {
            lastRecordedBattery = state.battery
            await historyStore.record(
                BatteryHistoryRecord(
                    timestamp: now,
                    event: .batterySnapshot,
                    leftBatteryPercent: state.battery.leftPercent.value,
                    rightBatteryPercent: state.battery.rightPercent.value,
                    caseBatteryPercent: state.battery.casePercent.value,
                    firmwareVersion: state.firmwareVersion.value
                )
            )
        }

        let isLowLeft = (state.battery.leftPercent.value ?? 100) <= lowBatteryThresholdPercent
            && state.battery.isLeftCharging != .known(true)
        let isLowRight = (state.battery.rightPercent.value ?? 100) <= lowBatteryThresholdPercent
            && state.battery.isRightCharging != .known(true)

        if (isLowLeft || isLowRight) && !recordedLowBatteryInSession {
            recordedLowBatteryInSession = true
            await historyStore.record(
                BatteryHistoryRecord(
                    timestamp: now,
                    event: .lowBattery,
                    leftBatteryPercent: state.battery.leftPercent.value,
                    rightBatteryPercent: state.battery.rightPercent.value,
                    caseBatteryPercent: state.battery.casePercent.value,
                    firmwareVersion: state.firmwareVersion.value
                )
            )
        }
    }

    public func historySummary() async -> BatteryHistorySummary {
        await historyStore.summary()
    }

    public func deleteAllHistory() async {
        await historyStore.deleteAll()
    }
}
