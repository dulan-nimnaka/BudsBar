import AppKit
import SwiftUI

/// Main-actor UI state store coordinating `BluetoothManager`, `DeviceMonitor`,
/// `ConnectionAnnouncer`, local preference stores, and bounded redacted diagnostics.
@MainActor
@Observable
public final class AppStateStore {
    public private(set) var deviceState: DeviceState
    public private(set) var pairedDevices: [DiscoveredBluetoothDevice] = []
    public private(set) var lastSelectedDevice: DiscoveredBluetoothDevice?
    public private(set) var permissionStatus: BluetoothPermissionStatus = .unknown
    public private(set) var appearance: AppearancePreferences
    public private(set) var announcements: AnnouncementPreferences
    public private(set) var availableVoices: [VoiceOption] = []
    public private(set) var savedEQProfiles: [CustomEqualizerProfile] = []
    public private(set) var savedTouchBackup: SavedTouchControlProfile?
    public private(set) var diagnosticsReport: String = ""
    public let capabilities: Buds3ProCapabilities

    private let bluetoothManager: BluetoothManager?
    private let deviceMonitor: DeviceMonitor?
    private let connectionAnnouncer: ConnectionAnnouncer?
    private let speechOutput: (any SpeechOutputProtocol)?
    private let logger: DiagnosticsLogger?
    private let appearanceStore: AppearancePreferencesStore
    private let announcementStore: AnnouncementPreferencesStore
    private let eqProfileStore: EqualizerProfileStore
    private let touchBackupStore: TouchControlProfileStore
    private var stateObservationTask: Task<Void, Never>?
    private var onStatusPresentationChanged: (() -> Void)?

    public init(
        deviceState: DeviceState = .initial,
        capabilities: Buds3ProCapabilities = .buds3ProDefault,
        bluetoothManager: BluetoothManager? = nil,
        deviceMonitor: DeviceMonitor? = nil,
        connectionAnnouncer: ConnectionAnnouncer? = nil,
        speechOutput: (any SpeechOutputProtocol)? = nil,
        logger: DiagnosticsLogger? = nil,
        appearanceStore: AppearancePreferencesStore = AppearancePreferencesStore(),
        announcementStore: AnnouncementPreferencesStore = AnnouncementPreferencesStore(),
        eqProfileStore: EqualizerProfileStore = EqualizerProfileStore(),
        touchBackupStore: TouchControlProfileStore = TouchControlProfileStore()
    ) {
        self.deviceState = deviceState
        self.capabilities = capabilities
        self.bluetoothManager = bluetoothManager
        self.deviceMonitor = deviceMonitor
        self.connectionAnnouncer = connectionAnnouncer
        self.speechOutput = speechOutput
        self.logger = logger
        self.appearanceStore = appearanceStore
        self.announcementStore = announcementStore
        self.eqProfileStore = eqProfileStore
        self.touchBackupStore = touchBackupStore
        self.appearance = appearanceStore.load()
        self.announcements = announcementStore.load()
        self.availableVoices = speechOutput?.availableVoices() ?? []
        self.savedEQProfiles = eqProfileStore.loadProfiles()
        self.savedTouchBackup = touchBackupStore.loadBackup()
    }

    public func setStatusPresentationHandler(_ handler: @escaping () -> Void) {
        onStatusPresentationChanged = handler
        handler()
    }

    public func apply(_ newState: DeviceState) {
        deviceState = newState
        onStatusPresentationChanged?()
        if let connectionAnnouncer {
            Task {
                await connectionAnnouncer.handleStateChange(newState)
            }
        }
    }

    public func reloadLocalStores() {
        appearance = appearanceStore.load()
        announcements = announcementStore.load()
        availableVoices = speechOutput?.availableVoices() ?? availableVoices
        savedEQProfiles = eqProfileStore.loadProfiles()
        savedTouchBackup = touchBackupStore.loadBackup()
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

    public func refreshPairedDevices() {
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
        }
    }

    public func connect(to device: DiscoveredBluetoothDevice) {
        lastSelectedDevice = device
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
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.setEqualizerPreset(preset) }
    }

    public func applyCustomEqualizer(bands: [Int]) {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.applyCustomEqualizer(bands: bands) }
    }

    public func requestCustomEqualizerData() {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.requestCustomEqualizerData() }
    }

    public func resetEqualizerToDefaults() {
        guard let deviceMonitor else { return }
        Task { try? await deviceMonitor.resetEqualizerToDefaults() }
    }

    public func saveCustomEQProfile(name: String, bands: [Int]) {
        let profile = CustomEqualizerProfile(name: name, bands: bands)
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
    }

    public func triggerTestAnnouncement() {
        guard let connectionAnnouncer else { return }
        let snapshot = deviceState
        Task {
            await connectionAnnouncer.triggerTestAnnouncement(for: snapshot)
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
        guard let logger else { return }
        Task { [weak self] in
            let report = await logger.exportRedactedReport()
            await MainActor.run {
                self?.diagnosticsReport = report
            }
        }
    }

    public func clearDiagnosticsLogs() {
        guard let logger else { return }
        Task { [weak self] in
            await logger.clear()
            await MainActor.run {
                self?.diagnosticsReport = ""
            }
        }
    }

    public func shutdown() async {
        stateObservationTask?.cancel()
        stateObservationTask = nil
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
    private lazy var notificationService = MacOSNotificationService(logger: logger)
    private lazy var audioMonitor = CoreAudioDeviceMonitor()
    private lazy var connectionAnnouncer = ConnectionAnnouncer(
        notificationService: notificationService,
        speechOutput: speechOutput,
        audioMonitor: audioMonitor,
        logger: logger
    )
    private lazy var bluetoothManager = BluetoothManager(logger: logger)
    private lazy var deviceMonitor = DeviceMonitor(bluetoothManager: bluetoothManager, logger: logger)
    private lazy var store = AppStateStore(
        bluetoothManager: bluetoothManager,
        deviceMonitor: deviceMonitor,
        connectionAnnouncer: connectionAnnouncer,
        speechOutput: speechOutput,
        logger: logger
    )
    private lazy var settingsController = SettingsWindowController(store: store)
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        store.startObserving()
        store.refreshPairedDevices()
        statusBarController = StatusBarController(store: store, settingsController: settingsController)
        Task { [logger] in
            await logger.log(.info, category: "App", "BudsBar launched")
        }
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

@main
struct BudsBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
