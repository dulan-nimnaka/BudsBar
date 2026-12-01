import Foundation

/// Capability matrix and safety guardrails for Samsung Galaxy Buds3 Pro (SM-R630).
/// Controls are only exposed in the UI when backed by a verified protocol implementation.
public struct Buds3ProCapabilities: Sendable, Equatable {
    public let model: BudsModel
    public let supportsCaseBattery: Bool
    public let supportsAdaptiveNoiseControl: Bool
    public let supportsDetectConversations: Bool
    public let supportsReadOnlyFirmwareInfo: Bool

    /// Firmware flashing is strictly disabled by default until full signature,
    /// model compatibility, transfer integrity, and recovery safety checks are met.
    public let firmwareFlashingEnabled: Bool

    public init(
        model: BudsModel = .galaxyBuds3Pro,
        supportsCaseBattery: Bool = true,
        supportsAdaptiveNoiseControl: Bool = true,
        supportsDetectConversations: Bool = true,
        supportsReadOnlyFirmwareInfo: Bool = true,
        firmwareFlashingEnabled: Bool = false
    ) {
        self.model = model
        self.supportsCaseBattery = supportsCaseBattery
        self.supportsAdaptiveNoiseControl = supportsAdaptiveNoiseControl
        self.supportsDetectConversations = supportsDetectConversations
        self.supportsReadOnlyFirmwareInfo = supportsReadOnlyFirmwareInfo
        self.firmwareFlashingEnabled = firmwareFlashingEnabled
    }

    public static let buds3ProDefault = Buds3ProCapabilities()
}
