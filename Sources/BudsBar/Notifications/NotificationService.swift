import Foundation
@preconcurrency import UserNotifications

/// Notification delivery abstraction decoupling macOS `UNUserNotificationCenter` for deterministic tests.
public protocol NotificationDeliveryProtocol: Sendable {
    func requestAuthorization() async -> Bool
    func deliver(title: String, body: String, playSound: Bool) async
}

/// Native macOS notification service guarded by an `.app` bundle check (`ADR-006`, `RISK-003`).
/// Calling `UNUserNotificationCenter.current()` from a bare SwiftPM CLI executable or test runner
/// throws an Objective-C exception, so unbundled runs safely no-op and log via `DiagnosticsLogger`.
public final class MacOSNotificationService: NotificationDeliveryProtocol, Sendable {
    private let logger: DiagnosticsLogger?

    public init(logger: DiagnosticsLogger? = nil) {
        self.logger = logger
    }

    public static var isRunningInAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public func requestAuthorization() async -> Bool {
        guard Self.isRunningInAppBundle else {
            await logger?.log(.debug, category: "Notifications", "Skipped UNUserNotificationCenter auth outside .app bundle")
            return false
        }

        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            await logger?.log(.warning, category: "Notifications", "Notification permission request failed: \(error)")
            return false
        }
    }

    public func deliver(title: String, body: String, playSound: Bool) async {
        guard Self.isRunningInAppBundle else {
            await logger?.log(.debug, category: "Notifications", "Skipped banner outside .app bundle: \(title)")
            return
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if playSound {
            content.sound = .default
        }

        let request = UNNotificationRequest(
            identifier: "budsbar.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )

        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            await logger?.log(.warning, category: "Notifications", "Failed to deliver notification: \(error)")
        }
    }
}
