import Foundation

/// Verified Samsung Galaxy Buds3 Pro (SM-R630) listening / noise-control wire modes
/// (`NOISE_CONTROLS` MsgID 120 & `NOISE_CONTROLS_UPDATE` MsgID 119).
public enum NoiseControlMode: UInt8, Sendable, Equatable, CaseIterable, Identifiable {
    case off = 0
    case anc = 1
    case ambient = 2
    case adaptive = 3

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .anc: return "ANC"
        case .ambient: return "Ambient"
        case .adaptive: return "Adaptive"
        }
    }

    public var symbolName: String {
        switch self {
        case .off: return "speaker.slash"
        case .anc: return "ear.badge.waveform"
        case .ambient: return "ear"
        case .adaptive: return "waveform"
        }
    }

    /// Preferred display order for quick-panel segmented pickers.
    public static let pickerOrder: [NoiseControlMode] = [.off, .ambient, .adaptive, .anc]
}

/// Verified conversation-awareness timeout durations (`SET_DETECT_CONVERSATIONS_DURATION`, MsgID 123).
public enum ConversationDetectDuration: UInt8, Sendable, Equatable, CaseIterable, Identifiable {
    case seconds5 = 0
    case seconds10 = 1
    case seconds15 = 2

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .seconds5: return "5 seconds"
        case .seconds10: return "10 seconds"
        case .seconds15: return "15 seconds"
        }
    }
}

/// Ambient sound tone customization presets (`CUSTOMIZE_AMBIENT_SOUND`, MsgID 130).
public enum AmbientSoundTone: UInt8, Sendable, Equatable, CaseIterable, Identifiable {
    case soft = 0
    case normal = 1
    case clear = 2

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .soft: return "Soft"
        case .normal: return "Normal"
        case .clear: return "Clear"
        }
    }
}

/// Immutable, Sendable snapshot of all Galaxy Buds3 Pro (SM-R630) noise-control settings.
/// Every unavailable field remains explicitly `.unknown` until confirmed from hardware telemetry.
public struct NoiseControlSettings: Sendable, Equatable {
    public static let ancLevelRange: ClosedRange<Int> = 0...4
    public static let ambientVolumeRange: ClosedRange<Int> = 0...2

    public let mode: TelemetryValue<NoiseControlMode>
    public let ancLevel: TelemetryValue<Int>
    public let ambientVolume: TelemetryValue<Int>
    public let extraHighAmbient: TelemetryValue<Bool>
    public let ambientCustomEnabled: TelemetryValue<Bool>
    public let ambientCustomLeft: TelemetryValue<Int>
    public let ambientCustomRight: TelemetryValue<Int>
    public let ambientCustomTone: TelemetryValue<AmbientSoundTone>
    public let detectConversations: TelemetryValue<Bool>
    public let detectConversationsDuration: TelemetryValue<ConversationDetectDuration>
    public let noiseControlsWithOneEarbud: TelemetryValue<Bool>
    public let sidetone: TelemetryValue<Bool>
    public let ambientDuringCalls: TelemetryValue<Bool>

    public init(
        mode: TelemetryValue<NoiseControlMode> = .unknown,
        ancLevel: TelemetryValue<Int> = .unknown,
        ambientVolume: TelemetryValue<Int> = .unknown,
        extraHighAmbient: TelemetryValue<Bool> = .unknown,
        ambientCustomEnabled: TelemetryValue<Bool> = .unknown,
        ambientCustomLeft: TelemetryValue<Int> = .unknown,
        ambientCustomRight: TelemetryValue<Int> = .unknown,
        ambientCustomTone: TelemetryValue<AmbientSoundTone> = .unknown,
        detectConversations: TelemetryValue<Bool> = .unknown,
        detectConversationsDuration: TelemetryValue<ConversationDetectDuration> = .unknown,
        noiseControlsWithOneEarbud: TelemetryValue<Bool> = .unknown,
        sidetone: TelemetryValue<Bool> = .unknown,
        ambientDuringCalls: TelemetryValue<Bool> = .unknown
    ) {
        self.mode = mode
        self.ancLevel = ancLevel
        self.ambientVolume = ambientVolume
        self.extraHighAmbient = extraHighAmbient
        self.ambientCustomEnabled = ambientCustomEnabled
        self.ambientCustomLeft = ambientCustomLeft
        self.ambientCustomRight = ambientCustomRight
        self.ambientCustomTone = ambientCustomTone
        self.detectConversations = detectConversations
        self.detectConversationsDuration = detectConversationsDuration
        self.noiseControlsWithOneEarbud = noiseControlsWithOneEarbud
        self.sidetone = sidetone
        self.ambientDuringCalls = ambientDuringCalls
    }

    public static let unknown = NoiseControlSettings()

    public func updating(
        mode: TelemetryValue<NoiseControlMode>? = nil,
        ancLevel: TelemetryValue<Int>? = nil,
        ambientVolume: TelemetryValue<Int>? = nil,
        extraHighAmbient: TelemetryValue<Bool>? = nil,
        ambientCustomEnabled: TelemetryValue<Bool>? = nil,
        ambientCustomLeft: TelemetryValue<Int>? = nil,
        ambientCustomRight: TelemetryValue<Int>? = nil,
        ambientCustomTone: TelemetryValue<AmbientSoundTone>? = nil,
        detectConversations: TelemetryValue<Bool>? = nil,
        detectConversationsDuration: TelemetryValue<ConversationDetectDuration>? = nil,
        noiseControlsWithOneEarbud: TelemetryValue<Bool>? = nil,
        sidetone: TelemetryValue<Bool>? = nil,
        ambientDuringCalls: TelemetryValue<Bool>? = nil
    ) -> NoiseControlSettings {
        NoiseControlSettings(
            mode: mode ?? self.mode,
            ancLevel: ancLevel ?? self.ancLevel,
            ambientVolume: ambientVolume ?? self.ambientVolume,
            extraHighAmbient: extraHighAmbient ?? self.extraHighAmbient,
            ambientCustomEnabled: ambientCustomEnabled ?? self.ambientCustomEnabled,
            ambientCustomLeft: ambientCustomLeft ?? self.ambientCustomLeft,
            ambientCustomRight: ambientCustomRight ?? self.ambientCustomRight,
            ambientCustomTone: ambientCustomTone ?? self.ambientCustomTone,
            detectConversations: detectConversations ?? self.detectConversations,
            detectConversationsDuration: detectConversationsDuration ?? self.detectConversationsDuration,
            noiseControlsWithOneEarbud: noiseControlsWithOneEarbud ?? self.noiseControlsWithOneEarbud,
            sidetone: sidetone ?? self.sidetone,
            ambientDuringCalls: ambientDuringCalls ?? self.ambientDuringCalls
        )
    }
}
