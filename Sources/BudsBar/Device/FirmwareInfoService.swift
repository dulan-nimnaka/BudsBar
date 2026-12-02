import Foundation

/// Read-only firmware metadata and availability summary for Galaxy Buds3 Pro (SM-R630).
/// Firmware flashing is strictly disabled by default (`REQ-013`, `RISK-005`).
public struct FirmwareInfo: Sendable, Equatable {
    public let installedVersion: TelemetryValue<String>
    public let latestVerifiedVersion: TelemetryValue<String>
    public let updateAvailable: Bool
    public let flashingEnabled: Bool

    public init(
        installedVersion: TelemetryValue<String> = .unknown,
        latestVerifiedVersion: TelemetryValue<String> = .unknown,
        updateAvailable: Bool = false,
        flashingEnabled: Bool = false
    ) {
        self.installedVersion = installedVersion
        self.latestVerifiedVersion = latestVerifiedVersion
        self.updateAvailable = updateAvailable
        self.flashingEnabled = flashingEnabled
    }

    public static let unknown = FirmwareInfo()
}

/// Separate advanced firmware module kept strictly read-only until all protocol,
/// signature, integrity, power, and interrupted-transfer recovery gates are met.
public struct FirmwareInfoService: Sendable {
    public let capabilities: Buds3ProCapabilities

    public init(capabilities: Buds3ProCapabilities = .buds3ProDefault) {
        self.capabilities = capabilities
    }

    /// Evaluates installed firmware against an optional caller-provided verified release identifier
    /// without making any network requests.
    public func evaluate(
        installedVersion: TelemetryValue<String>,
        latestVerifiedVersion: TelemetryValue<String> = .unknown
    ) -> FirmwareInfo {
        let updateAvailable: Bool
        if case .known(let installed) = installedVersion,
           case .known(let latest) = latestVerifiedVersion,
           !installed.isEmpty,
           !latest.isEmpty {
            updateAvailable = installed.compare(latest, options: .numeric) == .orderedAscending
        } else {
            updateAvailable = false
        }

        return FirmwareInfo(
            installedVersion: installedVersion,
            latestVerifiedVersion: latestVerifiedVersion,
            updateAvailable: updateAvailable,
            flashingEnabled: capabilities.firmwareFlashingEnabled
        )
    }
}
