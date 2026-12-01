import Foundation

/// Pure Swift builders for verified Samsung Galaxy Buds3 Pro (SM-R630)
/// noise-control SPP commands. All values are clamped to documented hardware bounds.
public enum NoiseControlCommands: Sendable {
    /// `NOISE_CONTROLS` (120): sets Off (0), ANC (1), Ambient (2), or Adaptive (3).
    public static func setMode(_ mode: NoiseControlMode) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.noiseControls.rawValue,
            type: .request,
            payload: Data([mode.rawValue])
        )
    }

    /// `NOISE_REDUCTION_LEVEL` (131): sets ANC strength clamped to `0...4` for SM-R630.
    public static func setAncLevel(_ level: Int) -> SPPMessage {
        let clamped = clamp(level, to: NoiseControlSettings.ancLevelRange)
        return SPPMessage(
            messageId: SamsungMessageID.noiseReductionLevel.rawValue,
            type: .request,
            payload: Data([UInt8(clamped)])
        )
    }

    /// `AMBIENT_VOLUME` (132): sets ambient volume clamped to `0...2`.
    public static func setAmbientVolume(_ level: Int) -> SPPMessage {
        let clamped = clamp(level, to: NoiseControlSettings.ambientVolumeRange)
        return SPPMessage(
            messageId: SamsungMessageID.ambientVolume.rawValue,
            type: .request,
            payload: Data([UInt8(clamped)])
        )
    }

    /// `EXTRA_HIGH_AMBIENT` (150): enables or disables extra-loud ambient sound.
    public static func setExtraHighAmbient(_ enabled: Bool) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.extraHighAmbient.rawValue,
            type: .request,
            payload: Data([enabled ? 1 : 0])
        )
    }

    /// `CUSTOMIZE_AMBIENT_SOUND` (130): per-side ambient gain (`0...2`) and tone (`0...2`).
    public static func setCustomizeAmbient(
        enabled: Bool,
        left: Int,
        right: Int,
        tone: AmbientSoundTone
    ) -> SPPMessage {
        let clampedLeft = UInt8(clamp(left, to: NoiseControlSettings.ambientVolumeRange))
        let clampedRight = UInt8(clamp(right, to: NoiseControlSettings.ambientVolumeRange))
        return SPPMessage(
            messageId: SamsungMessageID.customizeAmbientSound.rawValue,
            type: .request,
            payload: Data([enabled ? 1 : 0, clampedLeft, clampedRight, tone.rawValue])
        )
    }

    /// `SET_DETECT_CONVERSATIONS` (122): enables or disables Voice Detect / conversation awareness.
    public static func setDetectConversations(_ enabled: Bool) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.setDetectConversations.rawValue,
            type: .request,
            payload: Data([enabled ? 1 : 0])
        )
    }

    /// `SET_DETECT_CONVERSATIONS_DURATION` (123): sets duration (5s=0, 10s=1, 15s=2).
    public static func setDetectConversationsDuration(_ duration: ConversationDetectDuration) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.setDetectConversationsDuration.rawValue,
            type: .request,
            payload: Data([duration.rawValue])
        )
    }

    /// `SET_ANC_WITH_ONE_EARBUD` (111): allows noise controls when wearing a single earbud.
    public static func setNoiseControlsWithOneEarbud(_ enabled: Bool) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.setAncWithOneEarbud.rawValue,
            type: .request,
            payload: Data([enabled ? 1 : 0])
        )
    }

    /// `SET_SIDETONE` (139): enables or disables own-voice sidetone during calls.
    public static func setSidetone(_ enabled: Bool) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.setSidetone.rawValue,
            type: .request,
            payload: Data([enabled ? 1 : 0])
        )
    }

    /// `SET_CALL_PATH_CONTROL` (110): ambient sound during calls.
    /// Wire value is inverted (`0` = enabled, `1` = disabled) per verified SM-R630 protocol evidence.
    public static func setAmbientDuringCalls(_ enabled: Bool) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.setCallPathControl.rawValue,
            type: .request,
            payload: Data([enabled ? 0 : 1])
        )
    }

    public static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
