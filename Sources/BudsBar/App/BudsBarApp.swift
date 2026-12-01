import AppKit
import SwiftUI

/// Main-actor UI state store for the BudsBar application foundation.
@MainActor
@Observable
public final class AppStateStore {
    public private(set) var deviceState: DeviceState
    public let capabilities: Buds3ProCapabilities

    public init(
        deviceState: DeviceState = .initial,
        capabilities: Buds3ProCapabilities = .buds3ProDefault
    ) {
        self.deviceState = deviceState
        self.capabilities = capabilities
    }

    public func apply(_ newState: DeviceState) {
        deviceState = newState
    }
}

/// Minimal honest menu bar quick panel for the Phase 1 foundation.
/// Controls are added only in later phases as real Bluetooth backends are implemented.
struct FoundationPopoverView: View {
    let store: AppStateStore
    let onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "earbuds")
                    .font(.title2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("BudsBar")
                        .font(.headline)
                    Text(store.deviceState.connectionState.displayLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            Text("Samsung Galaxy Buds3 Pro (SM-R630)")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Quit BudsBar", action: onQuit)
                    .keyboardShortcut("q", modifiers: [.command])
            }
        }
        .padding(14)
        .frame(width: 260)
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
    private let store = AppStateStore()
    private let logger = DiagnosticsLogger()
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusBarController = StatusBarController(store: store)
        Task { [logger] in
            await logger.log(.info, category: "App", "BudsBar foundation launched")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusBarController?.teardown()
        statusBarController = nil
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
