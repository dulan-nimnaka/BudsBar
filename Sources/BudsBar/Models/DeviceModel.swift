import Foundation

/// Supported Samsung Galaxy Buds hardware model identifiers.
public enum BudsModel: String, Sendable, Equatable, CaseIterable {
    case galaxyBuds3Pro = "SM-R630"
    case unknown = "Unknown"

    public var displayName: String {
        switch self {
        case .galaxyBuds3Pro:
            return "Galaxy Buds3 Pro"
        case .unknown:
            return "Unknown Device"
        }
    }

    /// Primary verified SPP service UUID for Galaxy Buds3 Pro (SM-R630).
    public static let primarySPPServiceUUID = "2e73a4ad-332d-41fc-90e2-16bef06523f2"

    /// Ordered SDP lookup candidates (primary first, followed by standard and alternative fallbacks).
    public static let sppServiceUUIDCandidates: [String] = [
        "2e73a4ad-332d-41fc-90e2-16bef06523f2",
        "00001101-0000-1000-8000-00805f9b34fb",
        "f8620674-a1ed-41ab-a8b9-de9ad655729d"
    ]

    /// Identifies Galaxy Buds3 Pro from a Bluetooth advertised name without matching other models.
    public static func detect(from advertisedName: String) -> BudsModel {
        let normalized = advertisedName
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
        if normalized.contains("buds3pro") || normalized.contains("sm-r630") {
            return .galaxyBuds3Pro
        }
        return .unknown
    }
}

/// Explicit telemetry wrapper preventing fabricated or zero-default hardware values.
public enum TelemetryValue<Value: Sendable & Equatable>: Sendable, Equatable {
    case known(Value)
    case unknown

    public var value: Value? {
        if case .known(let v) = self {
            return v
        }
        return nil
    }
}

/// Earbud physical placement state decoded from Samsung status payloads.
public enum PlacementState: Sendable, Equatable {
    case unknown
    case wearing
    case notWearing
    case inCase
    case inClosedCase
    case charging
}

/// Individual earbud and charging case battery snapshot.
public struct BatteryTelemetry: Sendable, Equatable {
    public let leftPercent: TelemetryValue<Int>
    public let rightPercent: TelemetryValue<Int>
    public let casePercent: TelemetryValue<Int>
    public let isLeftCharging: TelemetryValue<Bool>
    public let isRightCharging: TelemetryValue<Bool>
    public let isCaseCharging: TelemetryValue<Bool>

    public init(
        leftPercent: TelemetryValue<Int> = .unknown,
        rightPercent: TelemetryValue<Int> = .unknown,
        casePercent: TelemetryValue<Int> = .unknown,
        isLeftCharging: TelemetryValue<Bool> = .unknown,
        isRightCharging: TelemetryValue<Bool> = .unknown,
        isCaseCharging: TelemetryValue<Bool> = .unknown
    ) {
        self.leftPercent = leftPercent
        self.rightPercent = rightPercent
        self.casePercent = casePercent
        self.isLeftCharging = isLeftCharging
        self.isRightCharging = isRightCharging
        self.isCaseCharging = isCaseCharging
    }

    public static let unknown = BatteryTelemetry()
}

/// Immutable, Sendable snapshot of the connected device state published to the UI.
public struct DeviceState: Sendable, Equatable {
    public let model: BudsModel
    public let deviceName: TelemetryValue<String>
    public let connectionState: ConnectionState
    public let battery: BatteryTelemetry
    public let leftPlacement: PlacementState
    public let rightPlacement: PlacementState
    public let firmwareVersion: TelemetryValue<String>
    public let noiseControl: NoiseControlSettings
    public let equalizer: EqualizerState
    public let touchControls: TouchControlSettings
    public let findMy: FindMyState

    public init(
        model: BudsModel = .unknown,
        deviceName: TelemetryValue<String> = .unknown,
        connectionState: ConnectionState = .disconnected,
        battery: BatteryTelemetry = .unknown,
        leftPlacement: PlacementState = .unknown,
        rightPlacement: PlacementState = .unknown,
        firmwareVersion: TelemetryValue<String> = .unknown,
        noiseControl: NoiseControlSettings = .unknown,
        equalizer: EqualizerState = .unknown,
        touchControls: TouchControlSettings = .unknown,
        findMy: FindMyState = .idle
    ) {
        self.model = model
        self.deviceName = deviceName
        self.connectionState = connectionState
        self.battery = battery
        self.leftPlacement = leftPlacement
        self.rightPlacement = rightPlacement
        self.firmwareVersion = firmwareVersion
        self.noiseControl = noiseControl
        self.equalizer = equalizer
        self.touchControls = touchControls
        self.findMy = findMy
    }

    public static let initial = DeviceState()
}
