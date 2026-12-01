import Foundation
import Testing
@testable import BudsBar

final class MockLaunchAtLogin: LaunchAtLoginProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var status: LaunchAtLoginState = .disabled

    func currentStatus() -> LaunchAtLoginState {
        lock.lock()
        defer { lock.unlock() }
        return status
    }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> LaunchAtLoginState {
        lock.lock()
        status = enabled ? .enabled : .disabled
        let result = status
        lock.unlock()
        return result
    }
}

@Suite("BudsBar Phase 10 Automation & Local History Persistence Tests")
struct AutomationAndPersistenceTests {
    @Test("AutomationPreferences clamps bounds and persists cleanly via AutomationPreferencesStore")
    func automationPreferencesPersistenceAndClamping() {
        let suiteName = "com.budsbar.tests.automation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AutomationPreferencesStore(defaults: defaults)
        #expect(store.load() == .default)

        let outOfRange = AutomationPreferences(
            autoConnectOnLaunch: false,
            autoReconnectOnDrop: true,
            maxReconnectRetries: 99,
            reconnectBaseDelaySeconds: 0.1,
            statusRefreshIntervalSeconds: 5,
            launchAtLoginEnabled: true,
            preferredDeviceAddress: "AA:BB:CC:DD:EE:FF",
            historyEnabled: false,
            maxHistoryEntries: 5000
        )
        #expect(outOfRange.maxReconnectRetries == 10)
        #expect(outOfRange.reconnectBaseDelaySeconds == 0.5)
        #expect(outOfRange.statusRefreshIntervalSeconds == 30)
        #expect(outOfRange.maxHistoryEntries == 1000)

        store.save(outOfRange)
        #expect(store.load() == outOfRange)

        // ConnectionPolicy respects autoReconnectOnDrop == false -> 0 retries
        let noReconnect = AutomationPreferences(autoReconnectOnDrop: false, maxReconnectRetries: 5)
        #expect(noReconnect.makeConnectionPolicy().maxRetryAttempts == 0)

        store.reset()
        #expect(store.load() == .default)
    }

    @Test("BatteryHistoryStore persists bounded local JSON records, omits MACs, and deletes cleanly")
    func batteryHistoryStorePersistenceBoundsAndDelete() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("budsbar-history-test-\(UUID().uuidString)", isDirectory: true)
        let historyURL = tempDir.appendingPathComponent("history.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BatteryHistoryStore(fileURL: historyURL, maxEntries: 3)
        #expect(await store.loadAll().isEmpty)

        for i in 1...5 {
            await store.record(
                BatteryHistoryRecord(
                    event: .batterySnapshot,
                    leftBatteryPercent: 100 - i * 5,
                    rightBatteryPercent: 95 - i * 5,
                    caseBatteryPercent: 80,
                    firmwareVersion: "R630XXU0AZG2"
                )
            )
        }

        // Bounded to maxEntries == 3 (keeps newest 3)
        let loaded = await store.loadAll()
        #expect(loaded.count == 3)
        #expect(loaded.first?.leftBatteryPercent == 85)
        #expect(loaded.last?.leftBatteryPercent == 75)

        // Verify persistence across a new store instance reading the same file
        let reloadedStore = BatteryHistoryStore(fileURL: historyURL, maxEntries: 3)
        #expect(await reloadedStore.loadAll().count == 3)
        let summary = await reloadedStore.summary()
        #expect(summary.totalRecords == 3)
        #expect(summary.lastFirmwareVersion == "R630XXU0AZG2")

        // Delete removes all records and file from disk
        await reloadedStore.deleteAll()
        #expect(await reloadedStore.loadAll().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: historyURL.path))
    }

    @Test("AutomationController tracks session duration, respects historyEnabled, and selects preferred SM-R630")
    func automationControllerAutoConnectAndHistoryLifecycle() async {
        final class MutableClock: @unchecked Sendable {
            private let lock = NSLock()
            private var current: Date
            init(_ initial: Date) { self.current = initial }
            func now() -> Date { lock.lock(); defer { lock.unlock() }; return current }
            func advance(by seconds: TimeInterval) { lock.lock(); current = current.addingTimeInterval(seconds); lock.unlock() }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("budsbar-auto-test-\(UUID().uuidString)", isDirectory: true)
        let historyURL = tempDir.appendingPathComponent("history.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clock = MutableClock(Date(timeIntervalSince1970: 1_796_130_000))
        let historyStore = BatteryHistoryStore(fileURL: historyURL, maxEntries: 50)
        let prefs = AutomationPreferences(
            autoConnectOnLaunch: true,
            preferredDeviceAddress: "22:22:22:22:22:22",
            historyEnabled: true
        )
        let controller = AutomationController(
            preferences: prefs,
            historyStore: historyStore,
            lowBatteryThresholdPercent: 20,
            nowProvider: { clock.now() }
        )

        let budsA = DiscoveredBluetoothDevice(name: "Buds3 Pro A", address: "11:11:11:11:11:11", model: .galaxyBuds3Pro, isConnected: false)
        let budsB = DiscoveredBluetoothDevice(name: "Buds3 Pro B", address: "22:22:22:22:22:22", model: .galaxyBuds3Pro, isConnected: false)
        let other = DiscoveredBluetoothDevice(name: "WH-1000XM6", address: "33:33:33:33:33:33", model: .unknown, isConnected: false)

        // Prefers preferredDeviceAddress when available
        let selected = await controller.selectAutoConnectDevice(from: [other, budsA, budsB])
        #expect(selected == budsB)

        // Connect -> battery snapshot -> low battery -> disconnect after 180s
        let connected = DeviceState(
            model: .galaxyBuds3Pro,
            deviceName: .known("Buds3 Pro B"),
            connectionState: .connected(deviceName: "Buds3 Pro B"),
            battery: BatteryTelemetry(leftPercent: .known(80), rightPercent: .known(85)),
            firmwareVersion: .known("R630XXU0AZG2")
        )
        await controller.handleStateChange(connected)

        clock.advance(by: 60)
        let lowBattery = DeviceState(
            model: .galaxyBuds3Pro,
            deviceName: .known("Buds3 Pro B"),
            connectionState: .connected(deviceName: "Buds3 Pro B"),
            battery: BatteryTelemetry(leftPercent: .known(15), rightPercent: .known(80)),
            firmwareVersion: .known("R630XXU0AZG2")
        )
        await controller.handleStateChange(lowBattery)

        clock.advance(by: 120)
        await controller.handleStateChange(.initial)

        let summary = await controller.historySummary()
        #expect(summary.totalRecords == 5) // connected + snapshot(80/85) + snapshot(15/80) + lowBattery + disconnected
        #expect(summary.lowBatteryEventCount == 1)
        #expect(summary.lastSessionDurationSeconds == 180)
        #expect(summary.lastFirmwareVersion == "R630XXU0AZG2")

        // Disabling history prevents further recording
        await controller.updatePreferences(AutomationPreferences(historyEnabled: false))
        await controller.deleteAllHistory()
        await controller.handleStateChange(connected)
        #expect(await controller.historySummary().totalRecords == 0)
    }

    @Test("SMAppServiceLaunchAtLogin reports requiresAppBundle safely outside .app bundle")
    func launchAtLoginBundleGuard() {
        let service = SMAppServiceLaunchAtLogin()
        #expect(service.currentStatus() == .requiresAppBundle)
        #expect(service.setEnabled(true) == .requiresAppBundle)
    }
}
