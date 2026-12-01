import Foundation

/// Pure Swift command builders for Samsung Galaxy Buds3 Pro (SM-R630)
/// hardware DSP equalizer messages (`EQUALIZER` 134, `CUSTOM_EQUALIZE_SEND` 137, `CUSTOM_EQUALIZE_RECV` 105).
public enum EqualizerCommands: Sendable {
    /// `EQUALIZER` (134): selects a hardware DSP preset.
    /// `useOneBasedWireIndex` supports confirming 0-based (`0...6`) vs 1-based (`1...7`) wire offset on SM-R630 (`RISK-001`).
    public static func setPreset(
        _ preset: EqualizerPreset,
        useOneBasedWireIndex: Bool = false
    ) -> SPPMessage {
        let wireValue = preset.rawValue &+ (useOneBasedWireIndex ? 1 : 0)
        return SPPMessage(
            messageId: SamsungMessageID.equalizer.rawValue,
            type: .request,
            payload: Data([wireValue])
        )
    }

    /// `CUSTOM_EQUALIZE_SEND` (137): transmits `[bandCount (9), band0...band8]`
    /// with each band gain clamped to `-10...10` and encoded as signed two's-complement `Int8`.
    public static func setCustomBands(_ bands: [Int]) -> SPPMessage {
        let normalized = CustomEqualizerProfile.normalizedBands(bands)
        var payload = Data(capacity: 1 + CustomEqualizerProfile.bandCount)
        payload.append(UInt8(CustomEqualizerProfile.bandCount))
        for gain in normalized {
            payload.append(UInt8(bitPattern: Int8(gain)))
        }
        return SPPMessage(
            messageId: SamsungMessageID.customEqualizeSend.rawValue,
            type: .request,
            payload: payload
        )
    }

    /// `CUSTOM_EQUALIZE_RECV` (105): queries the earbuds' stored preset curves and custom 9-band gains.
    public static func requestCustomEqualizerData() -> SPPMessage {
        SPPMessage(
            messageId: SamsungMessageID.customEqualizeRecv.rawValue,
            type: .request,
            payload: Data()
        )
    }

    /// Resets earbud DSP equalizer back to flat Normal preset (`0`).
    public static func resetToDefaults(useOneBasedWireIndex: Bool = false) -> SPPMessage {
        setPreset(.normal, useOneBasedWireIndex: useOneBasedWireIndex)
    }
}
