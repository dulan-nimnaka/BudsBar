import AppKit
import SwiftUI

/// Main-actor UI state store coordinating `BluetoothManager`, `DeviceMonitor`,
/// `ConnectionAnnouncer`, `AutomationController`, local preference stores, and bounded redacted diagnostics.
@MainActor
@Observable
public final class AppStateStore {
    public private(set) var deviceState: DeviceState
    public private(set) var pairedDevices: [DiscoveredBluetoothDevice] = []
    public private(set) var lastSelectedDevice: DiscoveredBluetoothDevice?
    public private(set) var permissionStatus: BluetoothPermissionStatus = .unknown
    public private(set) var appearance: AppearancePreferences
    public private(set) var announcements: AnnouncementPreferences
    public private(set) var automation: AutomationPreferences
    public private(set) var launchAtLoginStatus: LaunchAtLoginState
    public private(set) var historySummary: BatteryHistorySummary = .empty
    public private(set) var availableVoices: [VoiceOption] = []
    public private(set) var savedEQProfiles: [CustomEqualizerProfile] = []
    public private(set) var savedTouchBackup: SavedTouchControlProfile?
    public private(set) var securityMetrics: ProtocolSecurityMetrics = .zero
    public private(set) var diagnosticsReport: String = ""
    public private(set) var lastDispatchedCustomBands: [Int]?
    public let capabilities: Buds3ProCapabilities

    private let bluetoothManager: BluetoothManager?
    private let deviceMonitor: DeviceMonitor?
    private let connectionAnnouncer: ConnectionAnnouncer?
    private let automationController: AutomationController?
    private let launchAtLoginService: any LaunchAtLoginProtocol
    private let speechOutput: (any SpeechOutputProtocol)?
    private let logger: DiagnosticsLogger?
    private let appearanceStore: AppearancePreferencesStore
    private let announcementStore: AnnouncementPreferencesStore
    private let automationStore: AutomationPreferencesStore
    private let eqProfileStore: EqualizerProfileStore
    private let touchBackupStore: TouchControlProfileStore
    private let liveCustomEQDebounce: Duration
    private var stateObservationTask: Task<Void, Never>?
    private var touchActionTask: Task<Void, Never>?
    private var liveEQDebounceTask: Task<Void, Never>?
    private var onStatusPresentationChanged: (() -> Void)?

    public init(
        deviceState: DeviceState = .initial,
        capabilities: Buds3ProCapabilities = .buds3ProDefault,
        bluetoothManager: BluetoothManager? = nil,
        deviceMonitor: DeviceMonitor? = nil,
        connectionAnnouncer: ConnectionAnnouncer? = nil,
        automationController: AutomationController? = nil,
        launchAtLoginService: any LaunchAtLoginProtocol = SMAppServiceLaunchAtLogin(),
        speechOutput: (any SpeechOutputProtocol)? = nil,
        logger: DiagnosticsLogger? = nil,
        appearanceStore: AppearancePreferencesStore = AppearancePreferencesStore(),
        announcementStore: AnnouncementPreferencesStore = AnnouncementPreferencesStore(),
        automationStore: AutomationPreferencesStore = AutomationPreferencesStore(),
        eqProfileStore: EqualizerProfileStore = EqualizerProfileStore(),
        touchBackupStore: TouchControlProfileStore = TouchControlProfileStore(),
        liveCustomEQDebounce: Duration = .milliseconds(150)
    ) {
        self.deviceState = deviceState
        self.capabilities = capabilities
        self.bluetoothManager = bluetoothManager
        self.deviceMonitor = deviceMonitor
        self.connectionAnnouncer = connectionAnnouncer
        self.automationController = automationController
        self.launchAtLoginService = launchAtLoginService
        self.speechOutput = speechOutput
        self.logger = logger
        self.appearanceStore = appearanceStore
        self.announcementStore = announcementStore
        self.automationStore = automationStore
        self.eqProfileStore = eqProfileStore
        self.touchBackupStore = touchBackupStore
        self.liveCustomEQDebounce = liveCustomEQDebounce
        self.appearance = appearanceStore.load()
        self.announcements = announcementStore.load()
        self.automation = automationStore.load()
        self.launchAtLoginStatus = launchAtLoginService.currentStatus()
        self.availableVoices = speechOutput?.availableVoices() ?? []
        self.savedEQProfiles = eqProfileStore.loadProfiles()
        self.savedTouchBackup = touchBackupStore.loadBackup()
    }

    public func setStatusPresentationHandler(_ handler: @escaping () -> Void) {
        onStatusPresentationChanged = handler
        handler()
    }

    public func apply(_ newState: DeviceState) {
        if !newState.connectionState.isConnected {
            cancelPendingLiveCustomEQ()
            lastDispatchedCustomBands = nil
        }
        deviceState = newState
        onStatusPresentationChanged?()
        if let connectionAnnouncer {
            Task {
                await connectionAnnouncer.handleStateChange(newState)
            }
        }
        if let automationController {
            Task { [weak self] in
                await automationController.handleStateChange(newState)
                let summary = await automationController.historySummary()
                await MainActor.run {
                    self?.historySummary = summary
                }
            }
        }
    }

    public func reloadLocalStores() {
        appearance = appearanceStore.load()
        announcements = announcementStore.load()
        automation = automationStore.load()
        launchAtLoginStatus = launchAtLoginService.currentStatus()
        availableVoices = speechOutput?.availableVoices() ?? availableVoices
        savedEQProfiles = eqProfileStore.loadProfiles()
        savedTouchBackup = touchBackupStore.loadBackup()
        refreshHistorySummary()
        onStatusPresentationChanged?()
    }

    public func startObserving() {
        guard stateObservationTask == nil else { return }

        if let connectionAnnouncer {
            let currentPrefs = announcements
            Task {
                await connectionAnnouncer.updatePreferences(currentPrefs)
                _ = await connectionAnnouncer.requestNotificationAuthorization()
            }
        }

        if let automationController {
            let currentAuto = automation
            let lowThreshold = announcements.lowBatteryThresholdPercent
            Task { [weak self] in
                await automationController.updatePreferences(currentAuto)
                await automationController.updateLowBatteryThreshold(lowThreshold)
                let summary = await automationController.historySummary()
                await MainActor.run {
                    self?.historySummary = summary
                }
            }
        }

        if let bluetoothManager {
            let policy = automation.makeConnectionPolicy()
            Task {
                await bluetoothManager.updateConnectionPolicy(policy)
            }
        }

        if let deviceMonitor, let bluetoothManager {
            stateObservationTask = Task { [weak self] in
                await deviceMonitor.start()
                let permission = await bluetoothManager.permissionStatus()
                await MainActor.run {
                    self?.permissionStatus = permission
                }
                let stream = deviceMonitor.stateUpdates
                for await state in stream {
                    guard let self else { break }
                    self.apply(state)
                }
            }
            touchActionTask = Task { [weak self] in
                let actions = deviceMonitor.touchActionEvents
                for await action in actions {
                    guard let self else { break }
                    self.handleEarbudTouchAction(action)
                }
            }
        } else if let bluetoothManager {
            stateObservationTask = Task { [weak self] in
                await bluetoothManager.start()
                let permission = await bluetoothManager.permissionStatus()
                await MainActor.run {
                    self?.permissionStatus = permission
                }
                let stream = bluetoothManager.stateUpdates
                for await state in stream {
                    guard let self else { break }
                    self.apply(state)
                }
            }
        }
    }

    // MARK: - Discovery & Connection

    public func refreshPairedDevices(autoConnectIfConfigured: Bool = false) {
        guard let bluetoothManager else { return }
        Task { [weak self] in
            let permission = await bluetoothManager.permissionStatus()
            let found = await bluetoothManager.refreshPairedDevices()
            await MainActor.run {
                self?.permissionStatus = permission
                self?.pairedDevices = found
                if self?.lastSelectedDevice == nil, let first = found.first {
                    self?.lastSelectedDevice = first
                }
            }

            if autoConnectIfConfigured, let self, !self.deviceState.connectionState.isConnected {
                if let automationController = self.automationController,
                   let target = await automationController.selectAutoConnectDevice(from: found) {
                    await MainActor.run {
                        self.connect(to: target)
                    }
                }
            }
        }
    }

    public func connect(to device: DiscoveredBluetoothDevice) {
        lastSelectedDevice = device
        if automation.preferredDeviceAddress != device.address {
            updateAutomation(
                AutomationPreferences(
                    autoConnectOnLaunch: automation.autoConnectOnLaunch,
                    autoReconnectOnDrop: automation.autoReconnectOnDrop,
                    maxReconnectRetries: automation.maxReconnectRetries,
                    reconnectBaseDelaySeconds: automation.reconnectBaseDelaySeconds,
                    statusRefreshIntervalSeconds: automation.statusRefreshIntervalSeconds,
                    launchAtLoginEnabled: automation.launchAtLoginEnabled,
                    preferredDeviceAddress: device.address,
                    historyEnabled: automation.historyEnabled,
                    maxHistoryEntries: automation.maxHistoryEntries
                )
            )
        }
        guard let bluetoothManager else { return }
        Task {
            try? await bluetoothManager.connect(to: device)
        }
    }

    public func reconnectLastDevice() {
        guard let target = lastSelectedDevice ?? pairedDevices.first else { return }
        connect(to: target)
    }

    public func disconnect() {
        cancelPendingLiveCustomEQ()
        lastDispatchedCustomBands = nil
        guard let bluetoothManager else { return }
        Task {
            await bluetoothManager.disconnect()
        }
    }

    // MARK: - Noise Control Actions (Phase 5)

    public func setNoiseControlMode(_ mode: NoiseControlMode) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setNoiseControlMode(mode) }
    }

    public func setAncLevel(_ level: Int) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setAncLevel(level) }
    }

    public func setAmbientVolume(_ level: Int) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setAmbientVolume(level) }
    }

    public func setExtraHighAmbient(_ enabled: Bool) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setExtraHighAmbient(enabled) }
    }

    public func setDetectConversations(_ enabled: Bool) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setDetectConversations(enabled) }
    }

    public func setDetectConversationsDuration(_ duration: ConversationDetectDuration) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setDetectConversationsDuration(duration) }
    }

    public func setNoiseControlsWithOneEarbud(_ enabled: Bool) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setNoiseControlsWithOneEarbud(enabled) }
    }

    public func setSidetone(_ enabled: Bool) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setSidetone(enabled) }
    }

    public func setAmbientDuringCalls(_ enabled: Bool) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setAmbientDuringCalls(enabled) }
    }

    // MARK: - Equalizer Actions (Phase 6)

    public func setEqualizerPreset(_ preset: EqualizerPreset) {
        cancelPendingLiveCustomEQ()
        if preset != .custom {
            lastDispatchedCustomBands = nil
        }
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setEqualizerPreset(preset) }
    }

    public func applyCustomEqualizer(bands: [Int]) {
        cancelPendingLiveCustomEQ()
        let normalized = CustomEqualizerProfile.normalizedBands(bands)
        lastDispatchedCustomBands = normalized
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.applyCustomEqualizer(bands: normalized) }
    }

    /// Coalesces rapid 9-band slider adjustments into bounded custom DSP updates while adjusting live.
    public func scheduleLiveCustomEqualizer(bands: [Int], flushImmediately: Bool = false) {
        guard deviceState.connectionState.isConnected, deviceMonitor != nil else { return }
        let normalized = CustomEqualizerProfile.normalizedBands(bands)
        if normalized == lastDispatchedCustomBands, deviceState.equalizer.activePreset == .known(.custom) {
            return
        }
        if flushImmediately {
            applyCustomEqualizer(bands: normalized)
            return
        }
        cancelPendingLiveCustomEQ()
        let delay = liveCustomEQDebounce
        liveEQDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.deviceState.connectionState.isConnected else { return }
            self.applyCustomEqualizer(bands: normalized)
        }
    }

    public func requestCustomEqualizerData() {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.requestCustomEqualizerData() }
    }

    public func resetEqualizerToDefaults() {
        cancelPendingLiveCustomEQ()
        lastDispatchedCustomBands = nil
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.resetEqualizerToDefaults() }
    }

    private func cancelPendingLiveCustomEQ() {
        liveEQDebounceTask?.cancel()
        liveEQDebounceTask = nil
    }

    public func saveCustomEQProfile(name: String, bands: [Int]) {
        let cleanName = SecurityGuard.sanitizeUserLabel(name)
        guard !cleanName.isEmpty else { return }
        let profile = CustomEqualizerProfile(name: cleanName, bands: bands)
        eqProfileStore.saveProfile(profile)
        savedEQProfiles = eqProfileStore.loadProfiles()
    }

    public func deleteCustomEQProfile(id: UUID) {
        eqProfileStore.deleteProfile(id: id)
        savedEQProfiles = eqProfileStore.loadProfiles()
    }

    // MARK: - Earbud Touch Controls & Find My Earbuds (Phase 7)

    public func setTouchpadLock(_ locked: Bool) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setTouchpadLock(locked) }
    }

    public func setLeftTouchHoldAction(_ action: TouchHoldAction) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setLeftTouchHoldAction(action) }
    }

    public func setRightTouchHoldAction(_ action: TouchHoldAction) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setRightTouchHoldAction(action) }
    }

    public func saveTouchControlBackup() {
        guard let profile = deviceState.touchControls.makeBackupProfile() else { return }
        touchBackupStore.saveBackup(profile)
        savedTouchBackup = profile
    }

    public func restoreTouchControlBackup() {
        guard let backup = savedTouchBackup, let deviceMonitor else { return }
        Task { try? await deviceMonitor.restoreSavedTouchProfile(backup) }
    }

    public func startFindMyEarbuds(target: FindMyTarget) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.startFindMyEarbuds(target: target) }
    }

    public func stopFindMyEarbuds() {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.stopFindMyEarbuds() }
    }

    // MARK: - Notifications & Announcements (Phase 9)

    public func updateAnnouncements(_ updated: AnnouncementPreferences) {
        announcements = updated
        announcementStore.save(updated)
        if let connectionAnnouncer {
            Task {
                await connectionAnnouncer.updatePreferences(updated)
            }
        }
        if let automationController {
            Task {
                await automationController.updateLowBatteryThreshold(updated.lowBatteryThresholdPercent)
            }
        }
    }

    public func triggerTestAnnouncement() {
        guard let connectionAnnouncer else { return }
        let snapshot = deviceState
        Task {
            await connectionAnnouncer.triggerTestAnnouncement(for: snapshot)
        }
    }

    // MARK: - Smart Automation & Local History (Phase 10)

    public func updateAutomation(_ updated: AutomationPreferences) {
        automation = updated
        automationStore.save(updated)
        if let automationController {
            Task { [weak self] in
                await automationController.updatePreferences(updated)
                let summary = await automationController.historySummary()
                await MainActor.run {
                    self?.historySummary = summary
                }
            }
        }
        if let bluetoothManager {
            let policy = updated.makeConnectionPolicy()
            Task {
                await bluetoothManager.updateConnectionPolicy(policy)
            }
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        let resultingState = launchAtLoginService.setEnabled(enabled)
        launchAtLoginStatus = resultingState
        updateAutomation(
            AutomationPreferences(
                autoConnectOnLaunch: automation.autoConnectOnLaunch,
                autoReconnectOnDrop: automation.autoReconnectOnDrop,
                maxReconnectRetries: automation.maxReconnectRetries,
                reconnectBaseDelaySeconds: automation.reconnectBaseDelaySeconds,
                statusRefreshIntervalSeconds: automation.statusRefreshIntervalSeconds,
                launchAtLoginEnabled: resultingState.isEnabled,
                preferredDeviceAddress: automation.preferredDeviceAddress,
                historyEnabled: automation.historyEnabled,
                maxHistoryEntries: automation.maxHistoryEntries
            )
        )
    }

    public func refreshHistorySummary() {
        guard let automationController else { return }
        Task { [weak self] in
            let summary = await automationController.historySummary()
            await MainActor.run {
                self?.historySummary = summary
            }
        }
    }

    public func deleteAllHistory() {
        guard let automationController else { return }
        Task { [weak self] in
            await automationController.deleteAllHistory()
            await MainActor.run {
                self?.historySummary = .empty
            }
        }
    }

    // MARK: - Appearance & Diagnostics (Phase 8)

    public func updateAppearance(
        menuBarBatteryStyle: MenuBarBatteryStyle? = nil,
        colorScheme: AppColorSchemePreference? = nil,
        showConnectionIndicator: Bool? = nil
    ) {
        let updated = AppearancePreferences(
            menuBarBatteryStyle: menuBarBatteryStyle ?? appearance.menuBarBatteryStyle,
            colorScheme: colorScheme ?? appearance.colorScheme,
            showConnectionIndicator: showConnectionIndicator ?? appearance.showConnectionIndicator
        )
        appearance = updated
        appearanceStore.save(updated)
        onStatusPresentationChanged?()
    }

    public func refreshDiagnosticsReport() {
        Task { [weak self] in
            await self?.rebuildDiagnosticsReport()
        }
    }

    public func copyDiagnosticsReport() {
        Task { [weak self] in
            guard let self else { return }
            let freshReport = await self.rebuildDiagnosticsReport()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(freshReport, forType: .string)
        }
    }

    @discardableResult
    public func rebuildDiagnosticsReport() async -> String {
        let snapshotState = deviceState
        let caps = capabilities
        let historyEnabled = automation.historyEnabled
        let historyCount = historySummary.totalRecords
        let monitor = deviceMonitor
        let logActor = logger

        let metrics = await monitor?.snapshotSecurityMetrics() ?? .zero
        let rawLogs = await logActor?.exportRedactedReport() ?? ""
        let report = DiagnosticsReportBuilder.buildReport(
            deviceState: snapshotState,
            capabilities: caps,
            securityMetrics: metrics,
            historyEnabled: historyEnabled,
            historyRecordCount: historyCount,
            redactedLogText: rawLogs
        )
        securityMetrics = metrics
        diagnosticsReport = report
        return report
    }

    public func clearDiagnosticsLogs() {
        guard let logger else { return }
        Task { [weak self] in
            await logger.clear()
            await MainActor.run {
                self?.refreshDiagnosticsReport()
            }
        }
    }

    private func handleEarbudTouchAction(_ action: TouchHoldAction) {
        guard action == .spotify else { return }
        if let spotifyURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: spotifyURL, configuration: config) { [logger] _, error in
                if let error, let logger {
                    Task { await logger.log(.warning, category: "App", "Could not open Spotify: \(error.localizedDescription)") }
                }
            }
        } else if let logger {
            Task { await logger.log(.info, category: "App", "Spotify touch-and-hold received, but Spotify.app is not installed") }
        }
    }

    public func shutdown() async {
        cancelPendingLiveCustomEQ()
        lastDispatchedCustomBands = nil
        stateObservationTask?.cancel()
        stateObservationTask = nil
        touchActionTask?.cancel()
        touchActionTask = nil
        await speechOutput?.stopSpeaking()
        await deviceMonitor?.stop()
        await bluetoothManager?.stop()
    }
}

/// Manages a single reusable native macOS Settings window for the `LSUIElement` menu bar app.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let store: AppStateStore

    init(store: AppStateStore) {
        self.store = store
    }

    func show() {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: SettingsWindowView(store: store))
        let newWindow = NSWindow(contentViewController: hosting)
        newWindow.title = "BudsBar Settings"
        newWindow.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        newWindow.setContentSize(NSSize(width: 820, height: 580))
        newWindow.isReleasedWhenClosed = false
        newWindow.center()
        newWindow.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        window = newWindow
    }

    func close() {
        window?.close()
        window = nil
    }
}

/// Manages the macOS menu bar `NSStatusItem` and transient `NSPopover`.
@MainActor
final class StatusBarController: NSObject {
    private var statusItem: NSStatusItem?
    private let popover: NSPopover
    private let store: AppStateStore
    private let settingsController: SettingsWindowController

    init(store: AppStateStore, settingsController: SettingsWindowController) {
        self.store = store
        self.settingsController = settingsController
        self.popover = NSPopover()
        super.init()
        configureStatusItem()
        configurePopover()
        store.setStatusPresentationHandler { [weak self] in
            self?.updateStatusItemAppearance()
        }
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        statusItem = item
        updateStatusItemAppearance()
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: QuickPanelView(
                store: store,
                onOpenSettings: { [weak self] in
                    self?.popover.performClose(nil)
                    self?.settingsController.show()
                },
                onQuit: {
                    NSApplication.shared.terminate(nil)
                }
            )
        )
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let symbol = MenuBarStatusFormatter.symbolName(
            for: store.deviceState,
            showConnectionIndicator: store.appearance.showConnectionIndicator
        )
        let accessibilityLabel = MenuBarStatusFormatter.accessibilityLabel(for: store.deviceState)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: accessibilityLabel)
        button.title = MenuBarStatusFormatter.title(for: store.deviceState, preferences: store.appearance)
        button.toolTip = accessibilityLabel
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            store.refreshPairedDevices()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    func teardown() {
        popover.performClose(nil)
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = DiagnosticsLogger()
    private let speechOutput = AVFoundationSpeechAnnouncer()
    private let historyStore = BatteryHistoryStore()
    private let launchAtLoginService = SMAppServiceLaunchAtLogin()
    private lazy var notificationService = MacOSNotificationService(logger: logger)
    private lazy var audioMonitor = CoreAudioDeviceMonitor()
    private lazy var connectionAnnouncer = ConnectionAnnouncer(
        notificationService: notificationService,
        speechOutput: speechOutput,
        audioMonitor: audioMonitor,
        logger: logger
    )
    private lazy var automationController = AutomationController(historyStore: historyStore)
    private lazy var bluetoothManager = BluetoothManager(logger: logger)
    private lazy var deviceMonitor = DeviceMonitor(bluetoothManager: bluetoothManager, logger: logger)
    private lazy var store = AppStateStore(
        bluetoothManager: bluetoothManager,
        deviceMonitor: deviceMonitor,
        connectionAnnouncer: connectionAnnouncer,
        automationController: automationController,
        launchAtLoginService: launchAtLoginService,
        speechOutput: speechOutput,
        logger: logger
    )
    private lazy var settingsController = SettingsWindowController(store: store)
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        store.startObserving()
        store.refreshPairedDevices(autoConnectIfConfigured: true)
        statusBarController = StatusBarController(store: store, settingsController: settingsController)
        Task { [logger] in
            await logger.log(.info, category: "App", "BudsBar launched")
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        settingsController.close()
        statusBarController?.teardown()
        statusBarController = nil
        let storeRef = store
        Task {
            await storeRef.shutdown()
        }
    }
}

/// Pure AppKit `@main` entry point for the menu bar (`LSUIElement`) app.
/// Avoids SwiftUI's `Settings { EmptyView() }` scene, which macOS automatically opens
/// as an empty "BudsBar Settings" window when activating an app with no visible windows.
@MainActor
@main
enum BudsBarEntryPoint {
    private static var retainedDelegate: AppDelegate?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
