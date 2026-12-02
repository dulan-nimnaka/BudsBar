import Foundation
import Testing
@testable import BudsBar

@Suite("BudsBar Phase 8 Menu Bar UI & Settings Tests")
struct MenuBarAndSettingsTests {
    @Test("SettingsSection exposes all 10 required sections in order")
    func settingsSectionContainsAllTenSections() {
        #expect(SettingsSection.allCases.count == 10)
        #expect(SettingsSection.allCases == [
            .overview,
            .soundAndNoiseControl,
            .equalizer,
            .earbudControls,
            .findMyEarbuds,
            .connectionAndAutomation,
            .notifications,
            .appearance,
            .diagnostics,
            .about
        ])
    }

    @Test("MenuBarStatusFormatter never fabricates battery % when disconnected or unknown")
    func menuBarFormatterHonestyAndStyles() {
        let prefsLowest = AppearancePreferences(menuBarBatteryStyle: .lowestEarbud)
        let prefsBoth = AppearancePreferences(menuBarBatteryStyle: .leftAndRight)
        let prefsIcon = AppearancePreferences(menuBarBatteryStyle: .iconOnly)

        // Disconnected -> always empty title
        #expect(MenuBarStatusFormatter.title(for: .initial, preferences: prefsLowest) == "")
        #expect(MenuBarStatusFormatter.symbolName(for: .initial, showConnectionIndicator: true) == "earbuds.case")

        // Connected with unknown battery -> empty title (never fabricates 0%)
        let connectedUnknown = DeviceState(
            model: .galaxyBuds3Pro,
            deviceName: .known("Galaxy Buds3 Pro"),
            connectionState: .connected(deviceName: "Galaxy Buds3 Pro"),
            battery: .unknown
        )
        #expect(MenuBarStatusFormatter.title(for: connectedUnknown, preferences: prefsLowest) == "")
        #expect(MenuBarStatusFormatter.title(for: connectedUnknown, preferences: prefsBoth) == "")

        // Connected with L=82%, R=64% -> formats accurately per preference
        let connectedKnown = DeviceState(
            model: .galaxyBuds3Pro,
            deviceName: .known("Galaxy Buds3 Pro"),
            connectionState: .connected(deviceName: "Galaxy Buds3 Pro"),
            battery: BatteryTelemetry(leftPercent: .known(82), rightPercent: .known(64), casePercent: .known(90))
        )
        #expect(MenuBarStatusFormatter.title(for: connectedKnown, preferences: prefsLowest) == " 64%")
        #expect(MenuBarStatusFormatter.title(for: connectedKnown, preferences: prefsBoth) == " L 82% R 64%")
        #expect(MenuBarStatusFormatter.title(for: connectedKnown, preferences: prefsIcon) == "")
        #expect(MenuBarStatusFormatter.symbolName(for: connectedKnown, showConnectionIndicator: true) == "earbuds")
        #expect(MenuBarStatusFormatter.accessibilityLabel(for: connectedKnown).contains("Left 82%, Right 64%"))
    }

    @Test("AppearancePreferencesStore persists and resets preferences cleanly")
    func appearancePreferencesStorePersistence() {
        let suiteName = "com.budsbar.tests.appearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppearancePreferencesStore(defaults: defaults)
        #expect(store.load() == .default)

        let custom = AppearancePreferences(
            menuBarBatteryStyle: .leftAndRight,
            colorScheme: .dark,
            showConnectionIndicator: false
        )
        store.save(custom)
        #expect(store.load() == custom)

        store.reset()
        #expect(store.load() == .default)
    }

    @Test("AppStateStore persists appearance updates, EQ profiles, and redacted diagnostics on MainActor")
    @MainActor
    func appStateStoreAppearanceProfilesAndDiagnostics() async {
        let suiteName = "com.budsbar.tests.store.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let logger = DiagnosticsLogger()
        await logger.log(.info, category: "BT", "Connected AA:BB:CC:DD:EE:FF")

        let store = AppStateStore(
            logger: logger,
            appearanceStore: AppearancePreferencesStore(defaults: defaults),
            eqProfileStore: EqualizerProfileStore(defaults: defaults),
            touchBackupStore: TouchControlProfileStore(defaults: defaults)
        )

        store.updateAppearance(menuBarBatteryStyle: .leftAndRight, colorScheme: .dark)
        #expect(store.appearance.menuBarBatteryStyle == .leftAndRight)
        #expect(store.appearance.colorScheme == .dark)

        store.saveCustomEQProfile(name: "Warm Acoustic", bands: [2, 1, 0, 1, 2, 1, 0, -1, -2])
        #expect(store.savedEQProfiles.count == 1)
        #expect(store.savedEQProfiles.first?.name == "Warm Acoustic")

        store.refreshDiagnosticsReport()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(store.diagnosticsReport.contains("[REDACTED-MAC]"))
        #expect(!store.diagnosticsReport.contains("AA:BB:CC:DD:EE:FF"))
    }

    @Test("AppStateStore debounces live Custom EQ adjustments, deduplicates repeats, and cancels on preset switch")
    @MainActor
    func appStateStoreLiveCustomEqualizerCoalescing() async throws {
        let suiteName = "com.budsbar.tests.liveeq.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let transport = MockBluetoothTransport()
        let buds = DiscoveredBluetoothDevice(
            name: "Galaxy Buds3 Pro (1A2B)",
            address: "AA:BB:CC:DD:EE:FF",
            model: .galaxyBuds3Pro,
            isConnected: false
        )
        let logger = DiagnosticsLogger(maxEntries: 100)
        let manager = BluetoothManager(
            discovery: MockDeviceDiscovery(status: .authorized, devices: [buds]),
            transport: transport,
            logger: logger,
            connectionPolicy: ConnectionPolicy(attemptTimeout: .milliseconds(80), maxRetryAttempts: 0, retryBaseDelay: .milliseconds(10))
        )
        let monitor = DeviceMonitor(
            bluetoothManager: manager,
            logger: logger,
            commandTimeout: .milliseconds(80)
        )
        let store = AppStateStore(
            bluetoothManager: manager,
            deviceMonitor: monitor,
            logger: logger,
            appearanceStore: AppearancePreferencesStore(defaults: defaults),
            announcementStore: AnnouncementPreferencesStore(defaults: defaults),
            automationStore: AutomationPreferencesStore(defaults: defaults),
            eqProfileStore: EqualizerProfileStore(defaults: defaults),
            touchBackupStore: TouchControlProfileStore(defaults: defaults),
            liveCustomEQDebounce: .milliseconds(25)
        )

        store.startObserving()
        try await manager.connect(to: buds)
        try await Task.sleep(for: .milliseconds(30))

        // Rapid slider updates should coalesce down to only the final curve.
        store.scheduleLiveCustomEqualizer(bands: [-2, 0, 0, 0, 0, 0, 0, 0, 0])
        store.scheduleLiveCustomEqualizer(bands: [-4, 1, 0, 0, 0, 0, 0, 0, 0])
        store.scheduleLiveCustomEqualizer(bands: [3, 2, 1, 0, -1, 0, 1, 2, 4])

        try await Task.sleep(for: .milliseconds(70))

        let sentAfterBurst = await transport.sentPayloads
        var parser = SPPMessageParser()
        var customSendFrames: [SPPMessage] = []
        for chunk in sentAfterBurst {
            let parsed = parser.append(chunk)
            customSendFrames.append(contentsOf: parsed.messages.filter {
                $0.messageId == SamsungMessageID.customEqualizeSend.rawValue
            })
        }

        #expect(customSendFrames.count == 1)
        #expect(store.deviceState.equalizer.activePreset == .known(.custom))
        #expect(store.deviceState.equalizer.customBands == .known([3, 2, 1, 0, -1, 0, 1, 2, 4]))

        // Repeating the identical curve while already on .custom must not dispatch redundant packets.
        let payloadCountBeforeRepeat = sentAfterBurst.count
        store.scheduleLiveCustomEqualizer(bands: [3, 2, 1, 0, -1, 0, 1, 2, 4], flushImmediately: true)
        try await Task.sleep(for: .milliseconds(25))
        #expect(await transport.sentPayloads.count == payloadCountBeforeRepeat)

        // Switching to a built-in preset must cancel any pending debounced Custom EQ slider task.
        store.scheduleLiveCustomEqualizer(bands: [6, 5, 4, 3, 2, 1, 0, -1, -2])
        store.setEqualizerPreset(.normal)
        try await Task.sleep(for: .milliseconds(70))
        #expect(store.deviceState.equalizer.activePreset == .known(.normal))
        #expect(store.lastDispatchedCustomBands == nil)

        // Fresh diagnostics rebuild captures latest entries synchronously on MainActor.
        let latestReport = await store.rebuildDiagnosticsReport()
        #expect(latestReport == store.diagnosticsReport)
        #expect(latestReport.contains("TX SPP cmd id=137"))
        #expect(latestReport.contains("TX SPP cmd id=134"))

        await store.shutdown()
    }
}
