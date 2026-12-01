import Foundation

/// Errors enforcing safe read-before-write earbud customisation (`REQ-007`).
public enum EarbudControlError: Error, Sendable, Equatable {
    case existingSettingsNotRead
}

/// Pure Swift command builders for verified Samsung Galaxy Buds3 Pro (SM-R630)
/// touch customisation and Find My Earbuds opcodes.
public enum EarbudControlCommands: Sendable {
    /// `LOCK_TOUCHPAD` (144): SM-R630 uses 7-byte `AdvancedTouchLock`
    /// `[!lockAll, tap, doubleTap, tripleTap, hold, callDoubleTap, callHold]`.
    /// Byte 0 is inverted (`0` = lock all, `1` = unlock); bytes 1–6 toggle individual gestures.
    public static func setTouchpadLock(_ locked: Bool) -> SPPMessage {
        let value: UInt8 = locked ? 0 : 1
        return SPPMessage(
            messageId: SamsungMessageID.lockTouchpad.rawValue,
            type: .request,
            payload: Data(repeating: value, count: 7)
        )
    }

    /// `SET_TOUCHPAD_OPTION` (146): sets left and right touch-and-hold actions together `[left, right]`.
    public static func setTouchHoldActions(
        left: TouchHoldAction,
        right: TouchHoldAction
    ) -> SPPMessage {
        setTouchHoldActionsRaw(left: left.rawValue, right: right.rawValue)
    }

    /// `SET_TOUCHPAD_OPTION` (146): sends raw `[left, right]` nibbles so unmapped factory values can be preserved safely.
    public static func setTouchHoldActionsRaw(
        left: UInt8,
        right: UInt8
    ) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.setTouchpadOption.rawValue,
            type: .request,
            payload: Data([left, right])
        )
    }

    /// `SET_TOUCH_AND_HOLD_NOISE_CONTROLS` (121): sets per-side noise-control cycle masks `[leftMask, rightMask]`.
    public static func setNoiseControlCycle(
        left: NoiseControlCycleMask,
        right: NoiseControlCycleMask
    ) -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.setTouchAndHoldNoiseControls.rawValue,
            type: .request,
            payload: Data([left.rawValue, right.rawValue])
        )
    }

    /// `FIND_MY_EARBUDS_START` (160) or `FIND_MY_EARBUDS_ON_WEARING_START` (166): starts ringing earbuds.
    /// SM-R630 silently ignores `160` while either earbud reports `.wearing` and requires `166`.
    public static func startFindMyEarbuds(ringWhileWearing: Bool = false) -> SPPMessage {
        let messageId: SamsungMessageID = ringWhileWearing ? .findMyEarbudsOnWearingStart : .findMyEarbudsStart
        return SPPMessage(
            messageId: messageId.rawValue,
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
