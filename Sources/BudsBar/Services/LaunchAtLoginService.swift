import Foundation
import ServiceManagement

/// Abstraction over macOS `SMAppService.mainApp` for deterministic tests (`REQ-011`).
public protocol LaunchAtLoginProtocol: Sendable {
    func currentStatus() -> LaunchAtLoginState
    @discardableResult
    func setEnabled(_ enabled: Bool) -> LaunchAtLoginState
}

/// Native macOS 13+ Launch at Login controller using `SMAppService.mainApp`.
/// Gracefully reports `.requiresAppBundle` when running from an unbundled CLI/test executable (`ADR-006`).
public final class SMAppServiceLaunchAtLogin: LaunchAtLoginProtocol, Sendable {
    public init() {}

    public static var isRunningInAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public func currentStatus() -> LaunchAtLoginState {
        guard Self.isRunningInAppBundle else {
            return .requiresAppBundle
        }
        return mapStatus(SMAppService.mainApp.status)
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) -> LaunchAtLoginState {
        guard Self.isRunningInAppBundle else {
            return .requiresAppBundle
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return mapStatus(SMAppService.mainApp.status)
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    private func mapStatus(_ status: SMAppService.Status) -> LaunchAtLoginState {
        switch status {
        case .enabled:
            return .enabled
        case .notRegistered, .notFound:
            return .disabled
        case .requiresApproval:
            return .requiresApproval
        @unknown default:
            return .disabled
        }
    }
}
