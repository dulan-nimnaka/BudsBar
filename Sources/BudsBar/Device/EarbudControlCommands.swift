import Foundation

/// Errors enforcing safe read-before-write earbud customisation (`REQ-007`).
public enum EarbudControlError: Error, Sendable, Equatable {
    case existingSettingsNotRead
}

/// Pure Swift command builders for verified Samsung Galaxy Buds3 Pro (SM-R630)
/// touch customisation and Find My Earbuds opcodes.
public enum EarbudControlCommands: Sendable {
    /// `LOCK_TOUCHPAD` (144): locks (`1`) or unlocks (`0`) earbud touch/pinch gestures.
    public static func setTouchpadLock(_ locked: Bool) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.lockTouchpad.rawValue,
            type: .request,
            payload: Data([locked ? 1 : 0])
        )
    }

    /// `SET_TOUCHPAD_OPTION` (146): sets left and right touch-and-hold actions together `[left, right]`.
    public static func setTouchHoldActions(
        left: TouchHoldAction,
        right: TouchHoldAction
    ) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.setTouchpadOption.rawValue,
            type: .request,
            payload: Data([left.rawValue, right.rawValue])
        )
    }

    /// `SET_TOUCH_AND_HOLD_NOISE_CONTROLS` (121): sets per-side noise-control cycle masks `[rightMask, leftMask]`.
    public static func setNoiseControlCycle(
        left: NoiseControlCycleMask,
        right: NoiseControlCycleMask
    ) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.setTouchAndHoldNoiseControls.rawValue,
            type: .request,
            payload: Data([right.rawValue, left.rawValue])
        )
    }

    /// `FIND_MY_EARBUDS_START` (160): starts ringing earbuds.
    public static func startFindMyEarbuds() -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.findMyEarbudsStart.rawValue,
            type: .request,
            payload: Data()
        )
    }

    /// `FIND_MY_EARBUDS_STOP` (161): stops ringing earbuds.
    public static func stopFindMyEarbuds() -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.findMyEarbudsStop.rawValue,
            type: .request,
            payload: Data()
        )
    }

    /// `MUTE_EARBUD` (162): mutes left and/or right earbud while ringing `[leftMuted, rightMuted]`.
    public static func muteEarbuds(leftMuted: Bool, rightMuted: Bool) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.muteEarbud.rawValue,
            type: .request,
            payload: Data([leftMuted ? 1 : 0, rightMuted ? 1 : 0])
        )
    }
}
