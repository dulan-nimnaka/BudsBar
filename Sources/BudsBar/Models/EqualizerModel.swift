import Foundation

/// Samsung Galaxy Buds3 Pro (SM-R630) hardware DSP equalizer presets (`EQUALIZER`, MsgID 134).
public enum EqualizerPreset: UInt8, Sendable, Equatable, Codable, CaseIterable, Identifiable {
    case normal = 0
    case bassBoost = 1
    case soft = 2
    case dynamic = 3
    case clear = 4
    case trebleBoost = 5
    case custom = 6

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .normal: return "Normal"
        case .bassBoost: return "Bass Boost"
        case .soft: return "Soft"
        case .dynamic: return "Dynamic"
        case .clear: return "Clear"
        case .trebleBoost: return "Treble Boost"
        case .custom: return "Custom"
        }
    }

    public var symbolName: String {
        switch self {
        case .normal: return "slider.horizontal.3"
        case .bassBoost: return "speaker.wave.3"
        case .soft: return "cloud"
        case .dynamic: return "bolt"
        case .clear: return "sparkles"
        case .trebleBoost: return "speaker.wave.1"
        case .custom: return "slider.vertical.3"
        }
    }

    /// Standard non-custom built-in presets exposed in quick selectors.
    public static let builtInPresets: [EqualizerPreset] = [
        .normal, .bassBoost, .soft, .dynamic, .clear, .trebleBoost
    ]
}

/// Explicitly distinguishes hardware Samsung earbud DSP EQ from macOS software EQ (`REQ-006`).
public enum EqualizerEngineKind: String, Sendable, Equatable, Codable {
    case samsungEarbudDSP = "Earbud DSP"
    case macOSSoftwareEQ = "macOS Software EQ"
}

/// User-saved 9-band custom equalizer profile persisted locally.
public struct CustomEqualizerProfile: Sendable, Equatable, Codable, Identifiable {
    public static let bandCount: Int = 9
    public static let gainRange: ClosedRange<Int> = -10...10
    public static let bandFrequencyLabels: [String] = [
        "63 Hz", "125 Hz", "250 Hz", "500 Hz", "1 kHz", "2 kHz", "4 kHz", "8 kHz", "16 kHz"
    ]

    public let id: UUID
    public let name: String
    public let bands: [Int]

    public init(id: UUID = UUID(), name: String, bands: [Int]) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bands = Self.normalizedBands(bands)
    }

    public static let flatBands: [Int] = Array(repeating: 0, count: bandCount)

    /// Pads or truncates to exactly 9 bands and clamps each gain to `-10...10`.
    public static func normalizedBands(_ raw: [Int]) -> [Int] {
        var result = Array(repeating: 0, count: bandCount)
        for index in 0..<min(raw.count, bandCount) {
            result[index] = min(max(raw[index], gainRange.lowerBound), gainRange.upperBound)
        }
        return result
    }
}

/// Immutable, Sendable snapshot of the Galaxy Buds3 Pro (SM-R630) equalizer state.
/// `lastDSPCommandAcknowledged` becomes `true` ONLY when the earbuds confirm a DSP update (`REQ-006`).
public struct EqualizerState: Sendable, Equatable {
    public let engineKind: EqualizerEngineKind
    public let activePreset: TelemetryValue<EqualizerPreset>
    public let customBands: TelemetryValue<[Int]>
    public let presetCurves: [[Int]]
    public let lastDSPCommandAcknowledged: Bool

    public init(
        engineKind: EqualizerEngineKind = .samsungEarbudDSP,
        activePreset: TelemetryValue<EqualizerPreset> = .unknown,
        customBands: TelemetryValue<[Int]> = .unknown,
        presetCurves: [[Int]] = [],
        lastDSPCommandAcknowledged: Bool = false
    ) {
        self.engineKind = engineKind
        self.activePreset = activePreset
        self.customBands = customBands
        self.presetCurves = presetCurves
        self.lastDSPCommandAcknowledged = lastDSPCommandAcknowledged
    }

    public static let unknown = EqualizerState()

    public func updating(
        activePreset: TelemetryValue<EqualizerPreset>? = nil,
        customBands: TelemetryValue<[Int]>? = nil,
        presetCurves: [[Int]]? = nil,
        lastDSPCommandAcknowledged: Bool? = nil
    ) -> EqualizerState {
        EqualizerState(
            engineKind: engineKind,
            activePreset: activePreset ?? self.activePreset,
            customBands: customBands ?? self.customBands,
            presetCurves: presetCurves ?? self.presetCurves,
            lastDSPCommandAcknowledged: lastDSPCommandAcknowledged ?? self.lastDSPCommandAcknowledged
        )
    }
}
