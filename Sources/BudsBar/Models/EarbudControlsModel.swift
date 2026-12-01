import Foundation

/// Verified touch-and-hold actions for Galaxy Buds3 Pro (SM-R630) (`SET_TOUCHPAD_OPTION`, MsgID 146).
public enum TouchHoldAction: UInt8, Sendable, Equatable, Codable, CaseIterable, Identifiable {
    case voiceAssistant = 1
    case noiseControl = 2
    case volume = 3
    case spotify = 4

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .voiceAssistant: return "Voice Assistant"
        case .noiseControl: return "Switch Noise Controls"
        case .volume: return "Volume"
        case .spotify: return "Spotify"
        }
    }
}

/// 4-bit per-side noise-control cycle bitmask (`EXTENDED_STATUS_UPDATED[21]` & MsgID 121).
public struct NoiseControlCycleMask: OptionSet, Sendable, Equatable, Codable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue & 0x0F
    }

    public static let ambient  = NoiseControlCycleMask(rawValue: 1 << 0) // 0x01
    public static let adaptive = NoiseControlCycleMask(rawValue: 1 << 1) // 0x02
    public static let off      = NoiseControlCycleMask(rawValue: 1 << 2) // 0x04
    public static let anc      = NoiseControlCycleMask(rawValue: 1 << 3) // 0x08

    public static let ancAndAmbient: NoiseControlCycleMask = [.anc, .ambient]
    public static let ancAndOff: NoiseControlCycleMask = [.anc, .off]
    public static let allModes: NoiseControlCycleMask = [.anc, .ambient, .adaptive, .off]
}

/// Snapshot of user-saved earbud touch settings for backup and restore (`REQ-007`).
public struct SavedTouchControlProfile: Sendable, Equatable, Codable {
    public let touchpadLocked: Bool
    public let leftTouchHold: TouchHoldAction
    public let rightTouchHold: TouchHoldAction
    public let leftNoiseCycle: NoiseControlCycleMask
    public let rightNoiseCycle: NoiseControlCycleMask
    public let savedAt: Date

    public init(
        touchpadLocked: Bool,
        leftTouchHold: TouchHoldAction,
        rightTouchHold: TouchHoldAction,
        leftNoiseCycle: NoiseControlCycleMask,
        rightNoiseCycle: NoiseControlCycleMask,
        savedAt: Date = Date()
    ) {
        self.touchpadLocked = touchpadLocked
        self.leftTouchHold = leftTouchHold
        self.rightTouchHold = rightTouchHold
        self.leftNoiseCycle = leftNoiseCycle
        self.rightNoiseCycle = rightNoiseCycle
        self.savedAt = savedAt
    }
}

/// Immutable, Sendable state of Galaxy Buds3 Pro (SM-R630) touch/pinch controls.
/// `hasReadExistingSettings` enforces read-before-write protection (`REQ-007`).
public struct TouchControlSettings: Sendable, Equatable {
    public let touchpadLocked: TelemetryValue<Bool>
    public let leftTouchHold: TelemetryValue<TouchHoldAction>
    public let rightTouchHold: TelemetryValue<TouchHoldAction>
    public let rawLeftTouchHoldNibble: UInt8?
    public let rawRightTouchHoldNibble: UInt8?
    public let leftNoiseCycle: TelemetryValue<NoiseControlCycleMask>
    public let rightNoiseCycle: TelemetryValue<NoiseControlCycleMask>
    public let hasReadExistingSettings: Bool

    public init(
        touchpadLocked: TelemetryValue<Bool> = .unknown,
        leftTouchHold: TelemetryValue<TouchHoldAction> = .unknown,
        rightTouchHold: TelemetryValue<TouchHoldAction> = .unknown,
        rawLeftTouchHoldNibble: UInt8? = nil,
        rawRightTouchHoldNibble: UInt8? = nil,
        leftNoiseCycle: TelemetryValue<NoiseControlCycleMask> = .unknown,
        rightNoiseCycle: TelemetryValue<NoiseControlCycleMask> = .unknown,
        hasReadExistingSettings: Bool = false
    ) {
        self.touchpadLocked = touchpadLocked
        self.leftTouchHold = leftTouchHold
        self.rightTouchHold = rightTouchHold
        self.rawLeftTouchHoldNibble = rawLeftTouchHoldNibble ?? leftTouchHold.value?.rawValue
        self.rawRightTouchHoldNibble = rawRightTouchHoldNibble ?? rightTouchHold.value?.rawValue
        self.leftNoiseCycle = leftNoiseCycle
        self.rightNoiseCycle = rightNoiseCycle
        self.hasReadExistingSettings = hasReadExistingSettings
    }

    public static let unknown = TouchControlSettings()

    public func updating(
        touchpadLocked: TelemetryValue<Bool>? = nil,
        leftTouchHold: TelemetryValue<TouchHoldAction>? = nil,
        rightTouchHold: TelemetryValue<TouchHoldAction>? = nil,
        rawLeftTouchHoldNibble: UInt8?? = nil,
        rawRightTouchHoldNibble: UInt8?? = nil,
        leftNoiseCycle: TelemetryValue<NoiseControlCycleMask>? = nil,
        rightNoiseCycle: TelemetryValue<NoiseControlCycleMask>? = nil,
        hasReadExistingSettings: Bool? = nil
    ) -> TouchControlSettings {
        let resolvedLeft = leftTouchHold ?? self.leftTouchHold
        let resolvedRight = rightTouchHold ?? self.rightTouchHold
        let resolvedRawLeft: UInt8?
        if let explicitLeft = rawLeftTouchHoldNibble {
            resolvedRawLeft = explicitLeft
        } else if let newLeft = leftTouchHold {
            resolvedRawLeft = newLeft.value?.rawValue ?? self.rawLeftTouchHoldNibble
        } else {
            resolvedRawLeft = self.rawLeftTouchHoldNibble
        }
        let resolvedRawRight: UInt8?
        if let explicitRight = rawRightTouchHoldNibble {
            resolvedRawRight = explicitRight
        } else if let newRight = rightTouchHold {
            resolvedRawRight = newRight.value?.rawValue ?? self.rawRightTouchHoldNibble
        } else {
            resolvedRawRight = self.rawRightTouchHoldNibble
        }
        return TouchControlSettings(
            touchpadLocked: touchpadLocked ?? self.touchpadLocked,
            leftTouchHold: resolvedLeft,
            rightTouchHold: resolvedRight,
            rawLeftTouchHoldNibble: resolvedRawLeft,
            rawRightTouchHoldNibble: resolvedRawRight,
            leftNoiseCycle: leftNoiseCycle ?? self.leftNoiseCycle,
            rightNoiseCycle: rightNoiseCycle ?? self.rightNoiseCycle,
            hasReadExistingSettings: hasReadExistingSettings ?? self.hasReadExistingSettings
        )
    }

    /// Exports a savable backup profile if all core touch fields have been read from the earbuds.
    public func makeBackupProfile(savedAt: Date = Date()) -> SavedTouchControlProfile? {
        guard hasReadExistingSettings,
              let locked = touchpadLocked.value,
              let left = leftTouchHold.value,
              let right = rightTouchHold.value,
              let leftCycle = leftNoiseCycle.value,
              let rightCycle = rightNoiseCycle.value else {
            return nil
        }
        return SavedTouchControlProfile(
            touchpadLocked: locked,
            leftTouchHold: left,
            rightTouchHold: right,
            leftNoiseCycle: leftCycle,
            rightNoiseCycle: rightCycle,
            savedAt: savedAt
        )
    }
}

/// Target earbud selection for Find My Earbuds (`REQ-008`).
public enum FindMyTarget: String, Sendable, Equatable, CaseIterable, Identifiable {
    case left = "Left Earbud"
    case right = "Right Earbud"
    case both = "Both Earbuds"

    public var id: String { rawValue }
}

/// Active state of the Find My Earbuds ringing operation (`REQ-008`).
public struct FindMyState: Sendable, Equatable {
    public static let defaultAvailabilityWarning =
        "Sound playback may be unavailable when an earbud is disconnected or inside a closed charging case."

    public let isRinging: Bool
    public let activeTarget: FindMyTarget?
    public let availabilityWarning: String

    public init(
        isRinging: Bool = false,
        activeTarget: FindMyTarget? = nil,
        availabilityWarning: String = FindMyState.defaultAvailabilityWarning
    ) {
        self.isRinging = isRinging
        self.activeTarget = activeTarget
        self.availabilityWarning = availabilityWarning
    }

    public static let idle = FindMyState()
}
