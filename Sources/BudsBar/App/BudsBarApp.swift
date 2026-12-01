import AppKit
import SwiftUI

/// Main-actor UI state store observing `DeviceMonitor` (or `BluetoothManager`) immutable snapshots.
@MainActor
@Observable
public final class AppStateStore {
    public private(set) var deviceState: DeviceState
    public private(set) var pairedDevices: [DiscoveredBluetoothDevice] = []
    public private(set) var permissionStatus: BluetoothPermissionStatus = .unknown
    public let capabilities: Buds3ProCapabilities

    private let bluetoothManager: BluetoothManager?
    private let deviceMonitor: DeviceMonitor?
    private var stateObservationTask: Task<Void, Never>?

    public init(
        deviceState: DeviceState = .initial,
        capabilities: Buds3ProCapabilities = .buds3ProDefault,
        bluetoothManager: BluetoothManager? = nil,
        deviceMonitor: DeviceMonitor? = nil
    ) {
        self.deviceState = deviceState
        self.capabilities = capabilities
        self.bluetoothManager = bluetoothManager
        self.deviceMonitor = deviceMonitor
    }

    public func apply(_ newState: DeviceState) {
        deviceState = newState
    }

    public func startObserving() {
        guard stateObservationTask == nil else { return }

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
                    self.deviceState = state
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
                    self.deviceState = state
                }
            }
        }
    }

    public func refreshPairedDevices() {
        guard let bluetoothManager else { return }
        Task { [weak self] in
            let permission = await bluetoothManager.permissionStatus()
            let found = await bluetoothManager.refreshPairedDevices()
            await MainActor.run {
                self?.permissionStatus = permission
                self?.pairedDevices = found
            }
        }
    }

    public func connect(to device: DiscoveredBluetoothDevice) {
        guard let bluetoothManager else { return }
        Task {
            try? await bluetoothManager.connect(to: device)
        }
    }

    public func disconnect() {
        guard let bluetoothManager else { return }
        Task {
            await bluetoothManager.disconnect()
        }
    }

    public func setNoiseControlMode(_ mode: NoiseControlMode) {
        guard let deviceMonitor else { return }
        Task {
            try? await deviceMonitor.setNoiseControlMode(mode)
        }
    }

    public func setEqualizerPreset(_ preset: EqualizerPreset) {
        guard let deviceMonitor else { return }
        Task {
            try? await deviceMonitor.setEqualizerPreset(preset)
        }
    }

    public func shutdown() async {
        stateObservationTask?.cancel()
        stateObservationTask = nil
        await deviceMonitor?.stop()
        await bluetoothManager?.stop()
    }
}

/// Honest Phase 6 menu bar quick panel: displays real discovery, connection,
/// live battery/placement/charging cards (explicit "—" when unknown),
/// backend-wired Noise Control mode selector, Earbud DSP Equalizer selector, and read-only firmware.
struct FoundationPopoverView: View {
    let store: AppStateStore
    let onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: store.deviceState.connectionState.isConnected ? "earbuds" : "earbuds.case")
                    .font(.title2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.deviceState.deviceName.value ?? "BudsBar")
                        .font(.headline)
                    Text(store.deviceState.connectionState.displayLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if store.permissionStatus == .denied || store.permissionStatus == .restricted {
                Text(store.permissionStatus.displayLabel)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()

            if store.deviceState.connectionState.isConnected {
                HStack(spacing: 8) {
                    batteryCard(
                        title: "Left",
                        percent: store.deviceState.battery.leftPercent,
                        charging: store.deviceState.battery.isLeftCharging,
                        placement: store.deviceState.leftPlacement
                    )
                    batteryCard(
                        title: "Right",
                        percent: store.deviceState.battery.rightPercent,
                        charging: store.deviceState.battery.isRightCharging,
                        placement: store.deviceState.rightPlacement
                    )
                    batteryCard(
                        title: "Case",
                        percent: store.deviceState.battery.casePercent,
                        charging: store.deviceState.battery.isCaseCharging,
                        placement: nil
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Noise Control")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        ForEach(NoiseControlMode.pickerOrder) { mode in
                            let isSelected = store.deviceState.noiseControl.mode == .known(mode)
                            Button {
                                store.setNoiseControlMode(mode)
                            } label: {
                                VStack(spacing: 2) {
                                    Image(systemName: mode.symbolName)
                                        .font(.caption)
                                    Text(mode.displayName)
                                        .font(.system(size: 10))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                            }
                            .buttonStyle(.bordered)
                            .tint(isSelected ? .accentColor : nil)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Equalizer (\(store.deviceState.equalizer.engineKind.rawValue))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if store.deviceState.equalizer.activePreset != .unknown {
                            Text(store.deviceState.equalizer.lastDSPCommandAcknowledged ? "Confirmed" : "Pending")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Menu {
                        ForEach(EqualizerPreset.builtInPresets) { preset in
                            Button(preset.displayName) {
                                store.setEqualizerPreset(preset)
                            }
                        }
                    } label: {
                        HStack {
                            Text(store.deviceState.equalizer.activePreset.value?.displayName ?? "Unknown")
                                .font(.caption)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                }

                HStack {
                    Text("Firmware")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(store.deviceState.firmwareVersion.value ?? "Unknown")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                Button("Disconnect") {
                    store.disconnect()
                }
                .buttonStyle(.bordered)
            } else if store.pairedDevices.isEmpty {
                Text("No paired Galaxy Buds3 Pro (SM-R630) found.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.pairedDevices) { device in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                                .font(.subheadline)
                            Text(device.model.rawValue)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Connect") {
                            store.connect(to: device)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            Divider()

            HStack {
                Button("Refresh") {
                    store.refreshPairedDevices()
                }
                .controlSize(.small)
                Spacer()
                Button("Quit BudsBar", action: onQuit)
                    .keyboardShortcut("q", modifiers: [.command])
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    @ViewBuilder
    private func batteryCard(
        title: String,
        percent: TelemetryValue<Int>,
        charging: TelemetryValue<Bool>,
        placement: PlacementState?
    ) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 2) {
                Text(percent.value.map { "\($0)%" } ?? "—")
                    .font(.subheadline.weight(.semibold))
                if charging == .known(true) {
                    Image(systemName: "bolt.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                        .accessibilityLabel("Charging")
                }
            }
            if let placement, let label = placementLabel(placement) {
                Text(label)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func placementLabel(_ state: PlacementState) -> String? {
        switch state {
        case .wearing: return "In Ear"
        case .notWearing: return "Out"
        case .inCase, .inClosedCase: return "In Case"
        case .charging: return "Charging"
        case .unknown: return nil
        }
    }
}

@MainActor
final class StatusBarController: NSObject {
    private var statusItem: NSStatusItem?
    private let popover: NSPopover
    private let store: AppStateStore

    init(store: AppStateStore) {
        self.store = store
        self.popover = NSPopover()
        super.init()
        configureStatusItem()
        configurePopover()
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "earbuds", accessibilityDescription: "BudsBar")
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        statusItem = item
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: FoundationPopoverView(store: store) {
                NSApplication.shared.terminate(nil)
            }
        )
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
    private lazy var bluetoothManager = BluetoothManager(logger: logger)
    private lazy var deviceMonitor = DeviceMonitor(bluetoothManager: bluetoothManager, logger: logger)
    private lazy var store = AppStateStore(bluetoothManager: bluetoothManager, deviceMonitor: deviceMonitor)
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        store.startObserving()
        store.refreshPairedDevices()
        statusBarController = StatusBarController(store: store)
        Task { [logger] in
            await logger.log(.info, category: "App", "BudsBar launched")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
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
