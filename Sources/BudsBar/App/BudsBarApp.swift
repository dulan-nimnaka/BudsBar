import AppKit
import SwiftUI

/// Main-actor UI state store observing `BluetoothManager` immutable snapshots.
@MainActor
@Observable
public final class AppStateStore {
    public private(set) var deviceState: DeviceState
    public private(set) var pairedDevices: [DiscoveredBluetoothDevice] = []
    public private(set) var permissionStatus: BluetoothPermissionStatus = .unknown
    public let capabilities: Buds3ProCapabilities

    private let bluetoothManager: BluetoothManager?
    private var stateObservationTask: Task<Void, Never>?

    public init(
        deviceState: DeviceState = .initial,
        capabilities: Buds3ProCapabilities = .buds3ProDefault,
        bluetoothManager: BluetoothManager? = nil
    ) {
        self.deviceState = deviceState
        self.capabilities = capabilities
        self.bluetoothManager = bluetoothManager
    }

    public func apply(_ newState: DeviceState) {
        deviceState = newState
    }

    public func startObserving() {
        guard let bluetoothManager, stateObservationTask == nil else { return }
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

    public func shutdown() async {
        stateObservationTask?.cancel()
        stateObservationTask = nil
        await bluetoothManager?.stop()
    }
}

/// Honest Phase 2 menu bar quick panel: displays real discovery and RFCOMM connection controls only.
/// Battery, ANC, EQ, and touch controls are intentionally omitted until their protocol backends ship.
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
        .frame(width: 280)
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
    private lazy var store = AppStateStore(bluetoothManager: bluetoothManager)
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
