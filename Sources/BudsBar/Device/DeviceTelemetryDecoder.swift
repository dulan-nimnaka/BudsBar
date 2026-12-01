import Foundation

/// Decoded telemetry snapshot extracted from a Samsung `STATUS_UPDATED` (96)
/// or `EXTENDED_STATUS_UPDATED` (97) payload for Galaxy Buds3 Pro (SM-R630).
public struct DecodedStatusTelemetry: Sendable, Equatable {
    public let revision: TelemetryValue<Int>
    public let battery: BatteryTelemetry
    public let leftPlacement: PlacementState
    public let rightPlacement: PlacementState
    public let isCoupled: TelemetryValue<Bool>
    public let noiseControl: NoiseControlSettings?
    public let equalizerPreset: TelemetryValue<EqualizerPreset>?
    public let touchControls: TouchControlSettings?

    public init(
        revision: TelemetryValue<Int> = .unknown,
        battery: BatteryTelemetry = .unknown,
        leftPlacement: PlacementState = .unknown,
        rightPlacement: PlacementState = .unknown,
        isCoupled: TelemetryValue<Bool> = .unknown,
        noiseControl: NoiseControlSettings? = nil,
        equalizerPreset: TelemetryValue<EqualizerPreset>? = nil,
        touchControls: TouchControlSettings? = nil
    ) {
        self.revision = revision
        self.battery = battery
        self.leftPlacement = leftPlacement
        self.rightPlacement = rightPlacement
        self.isCoupled = isCoupled
        self.noiseControl = noiseControl
        self.equalizerPreset = equalizerPreset
        self.touchControls = touchControls
    }
}

/// Decoded response from `CUSTOM_EQUALIZE_RECV` (MsgID 105 / 0x69).
public struct DecodedCustomEqualizer: Sendable, Equatable {
    public let presetCount: Int
    public let bandCount: Int
    public let presetCurves: [[Int]]
    public let customBands: [Int]

    public init(presetCount: Int, bandCount: Int, presetCurves: [[Int]], customBands: [Int]) {
        self.presetCount = presetCount
        self.bandCount = bandCount
        self.presetCurves = presetCurves
        self.customBands = customBands
    }
}

/// Pure Swift decoder for verified Samsung Galaxy Buds3 Pro (SM-R630) monitoring messages.
/// Never fabricates or estimates missing telemetry — unavailable or sentinel values always decode to `.unknown`.
public enum DeviceTelemetryDecoder: Sendable {
    /// Decodes `STATUS_UPDATED` (MsgID 96 / 0x60) payload.
    public static func decodeStatusUpdated(_ payload: Data) -> DecodedStatusTelemetry? {
        guard payload.count >= 7 else { return nil }
        let base = payload.startIndex

        let revision = Int(payload[base])
        let batteryL = decodeBatteryPercent(payload[base + 1])
        let batteryR = decodeBatteryPercent(payload[base + 2])
        let isCoupled = payload[base + 3] != 0
        let placementByte = payload[base + 5]
        let leftPlacement = decodePlacement((placementByte & 0xF0) >> 4)
        let rightPlacement = decodePlacement(placementByte & 0x0F)
        let batteryCase = decodeBatteryPercent(payload[base + 6])

        let (leftCharging, rightCharging, caseCharging): (
            TelemetryValue<Bool>,
            TelemetryValue<Bool>,
            TelemetryValue<Bool>
        )
        if payload.count >= 8 {
            let chargingByte = payload[base + 7]
            leftCharging = .known((chargingByte & 0x10) != 0)
            rightCharging = .known((chargingByte & 0x04) != 0)
            caseCharging = .known((chargingByte & 0x01) != 0)
        } else {
            leftCharging = .unknown
            rightCharging = .unknown
            caseCharging = .unknown
        }

        return DecodedStatusTelemetry(
            revision: .known(revision),
            battery: BatteryTelemetry(
                leftPercent: batteryL,
                rightPercent: batteryR,
                casePercent: batteryCase,
                isLeftCharging: leftCharging,
                isRightCharging: rightCharging,
                isCaseCharging: caseCharging
            ),
            leftPlacement: leftPlacement,
            rightPlacement: rightPlacement,
            isCoupled: .known(isCoupled),
            noiseControl: nil,
            equalizerPreset: nil,
            touchControls: nil
        )
    }

    /// Decodes `EXTENDED_STATUS_UPDATED` (MsgID 97 / 0x61) payload for Galaxy Buds3 Pro (SM-R630).
    /// Offsets include battery (`[2]`, `[3]`, `[7]`), placement (`[6]`), equalizer (`[9]`),
    /// touch lock (`[10]` bit 7), L/R touch-and-hold (`[11]`), noise mode (`[12]`),
    /// L/R noise cycle masks (`[21]`), noise details (`[23..34]`, `[44]`), and charging (`[42]`).
    public static func decodeExtendedStatusUpdated(_ payload: Data) -> DecodedStatusTelemetry? {
        guard payload.count >= 8 else { return nil }
        let base = payload.startIndex

        let revision = Int(payload[base])
        let batteryL = decodeBatteryPercent(payload[base + 2])
        let batteryR = decodeBatteryPercent(payload[base + 3])
        let isCoupled = payload[base + 4] != 0
        let placementByte = payload[base + 6]
        let leftPlacement = decodePlacement((placementByte & 0xF0) >> 4)
        let rightPlacement = decodePlacement(placementByte & 0x0F)
        let batteryCase = decodeBatteryPercent(payload[base + 7])

        let (leftCharging, rightCharging, caseCharging): (
            TelemetryValue<Bool>,
            TelemetryValue<Bool>,
            TelemetryValue<Bool>
        )
        if payload.count >= 43 {
            let chargingByte = payload[base + 42]
            leftCharging = .known((chargingByte & 0x10) != 0)
            rightCharging = .known((chargingByte & 0x04) != 0)
            caseCharging = .known((chargingByte & 0x01) != 0)
        } else {
            leftCharging = .unknown
            rightCharging = .unknown
            caseCharging = .unknown
        }

        let eqPreset: TelemetryValue<EqualizerPreset> = payload.count > 9
            ? EqualizerPreset(rawValue: payload[base + 9]).map { .known($0) } ?? .unknown
            : .unknown

        // Touch controls (Buds2+ / Buds3 Pro): [10] bit 7 == 0 means touchpad locked.
        let touchpadLocked: TelemetryValue<Bool> = payload.count > 10
            ? .known((payload[base + 10] & 0x80) == 0)
            : .unknown

        let (leftTouchHold, rightTouchHold, rawLeftNibble, rawRightNibble): (
            TelemetryValue<TouchHoldAction>,
            TelemetryValue<TouchHoldAction>,
            UInt8?,
            UInt8?
        )
        if payload.count > 11 {
            let touchByte = payload[base + 11]
            let leftNib = (touchByte & 0xF0) >> 4
            let rightNib = touchByte & 0x0F
            rawLeftNibble = leftNib
            rawRightNibble = rightNib
            leftTouchHold = TouchHoldAction(rawValue: leftNib).map { .known($0) } ?? .unknown
            rightTouchHold = TouchHoldAction(rawValue: rightNib).map { .known($0) } ?? .unknown
        } else {
            rawLeftNibble = nil
            rawRightNibble = nil
            leftTouchHold = .unknown
            rightTouchHold = .unknown
        }

        let (leftNoiseCycle, rightNoiseCycle): (
            TelemetryValue<NoiseControlCycleMask>,
            TelemetryValue<NoiseControlCycleMask>
        )
        if payload.count > 21 {
            let cycleByte = payload[base + 21]
            rightNoiseCycle = .known(NoiseControlCycleMask(rawValue: cycleByte & 0x0F))
            leftNoiseCycle = .known(NoiseControlCycleMask(rawValue: (cycleByte & 0xF0) >> 4))
        } else {
            leftNoiseCycle = .unknown
            rightNoiseCycle = .unknown
        }

        let touchSettings = TouchControlSettings(
            touchpadLocked: touchpadLocked,
            leftTouchHold: leftTouchHold,
            rightTouchHold: rightTouchHold,
            rawLeftTouchHoldNibble: rawLeftNibble,
            rawRightTouchHoldNibble: rawRightNibble,
            leftNoiseCycle: leftNoiseCycle,
            rightNoiseCycle: rightNoiseCycle,
            hasReadExistingSettings: payload.count > 11
        )

        let mode: TelemetryValue<NoiseControlMode> = payload.count > 12
            ? NoiseControlMode(rawValue: payload[base + 12]).map { .known($0) } ?? .unknown
            : .unknown

        let ambientVolume: TelemetryValue<Int> = payload.count > 23
            ? .known(NoiseControlCommands.clamp(Int(payload[base + 23]), to: NoiseControlSettings.ambientVolumeRange))
            : .unknown

        let ancLevel: TelemetryValue<Int> = payload.count > 24
            ? .known(NoiseControlCommands.clamp(Int(payload[base + 24]), to: NoiseControlSettings.ancLevelRange))
            : .unknown

        let detectConversations: TelemetryValue<Bool> = payload.count > 26
            ? .known(payload[base + 26] == 1)
            : .unknown

        let detectConversationsDuration: TelemetryValue<ConversationDetectDuration> = payload.count > 27
            ? ConversationDetectDuration(rawValue: payload[base + 27]).map { .known($0) } ?? .unknown
            : .unknown

        let ncWithOneEarbud: TelemetryValue<Bool> = payload.count > 28
            ? .known(payload[base + 28] == 1)
            : .unknown

        let ambientCustomEnabled: TelemetryValue<Bool> = payload.count > 29
            ? .known(payload[base + 29] == 1)
            : .unknown

        let (ambientCustomLeft, ambientCustomRight): (TelemetryValue<Int>, TelemetryValue<Int>) = payload.count > 30
            ? (
                .known(NoiseControlCommands.clamp(Int((payload[base + 30] & 0xF0) >> 4), to: NoiseControlSettings.ambientVolumeRange)),
                .known(NoiseControlCommands.clamp(Int(payload[base + 30] & 0x0F), to: NoiseControlSettings.ambientVolumeRange))
            )
            : (.unknown, .unknown)

        let ambientCustomTone: TelemetryValue<AmbientSoundTone> = payload.count > 31
            ? AmbientSoundTone(rawValue: payload[base + 31]).map { .known($0) } ?? .unknown
            : .unknown

        let sidetone: TelemetryValue<Bool> = payload.count > 33
            ? .known(payload[base + 33] == 1)
            : .unknown

        let ambientDuringCalls: TelemetryValue<Bool> = payload.count > 34
            ? .known(payload[base + 34] == 0)
            : .unknown

        let extraHighAmbient: TelemetryValue<Bool> = payload.count > 44
            ? .known(payload[base + 44] == 1)
            : .unknown

        let noiseSettings = NoiseControlSettings(
            mode: mode,
            ancLevel: ancLevel,
            ambientVolume: ambientVolume,
            extraHighAmbient: extraHighAmbient,
            ambientCustomEnabled: ambientCustomEnabled,
            ambientCustomLeft: ambientCustomLeft,
            ambientCustomRight: ambientCustomRight,
            ambientCustomTone: ambientCustomTone,
            detectConversations: detectConversations,
            detectConversationsDuration: detectConversationsDuration,
            noiseControlsWithOneEarbud: ncWithOneEarbud,
            sidetone: sidetone,
            ambientDuringCalls: ambientDuringCalls
        )

        return DecodedStatusTelemetry(
            revision: .known(revision),
            battery: BatteryTelemetry(
                leftPercent: batteryL,
                rightPercent: batteryR,
                casePercent: batteryCase,
                isLeftCharging: leftCharging,
                isRightCharging: rightCharging,
                isCaseCharging: caseCharging
            ),
            leftPlacement: leftPlacement,
            rightPlacement: rightPlacement,
            isCoupled: .known(isCoupled),
            noiseControl: noiseSettings,
            equalizerPreset: eqPreset,
            touchControls: touchSettings
        )
    }

    /// Decodes push-event `NOISE_CONTROLS_UPDATE` (MsgID 119 / 0x77).
    public static func decodeNoiseControlsUpdate(_ payload: Data) -> NoiseControlMode? {
        guard let firstByte = payload.first else { return nil }
        return NoiseControlMode(rawValue: firstByte)
    }

    /// Decodes `CUSTOM_EQUALIZE_RECV` (MsgID 105 / 0x69).
    public static func decodeCustomEqualizerData(_ payload: Data) -> DecodedCustomEqualizer? {
        guard payload.count >= 2 else { return nil }
        let base = payload.startIndex
        let presetCount = Int(payload[base])
        let bandCount = Int(payload[base + 1])

        guard presetCount >= 1, bandCount >= 1, bandCount <= 32 else {
            return nil
        }

        let presetTableBytes = (presetCount - 1) * bandCount
        let customOffset = 2 + presetTableBytes
        guard customOffset + bandCount <= payload.count else {
            return nil
        }

        var curves: [[Int]] = [Array(repeating: 0, count: bandCount)]
        for presetIdx in 0..<(presetCount - 1) {
            let start = base + 2 + (presetIdx * bandCount)
            var curve: [Int] = []
            curve.reserveCapacity(bandCount)
            for b in 0..<bandCount {
                let signed = Int(Int8(bitPattern: payload[start + b]))
                curve.append(min(max(signed, CustomEqualizerProfile.gainRange.lowerBound), CustomEqualizerProfile.gainRange.upperBound))
            }
            curves.append(curve)
        }

        var customBands: [Int] = []
        customBands.reserveCapacity(bandCount)
        for b in 0..<bandCount {
            let signed = Int(Int8(bitPattern: payload[base + customOffset + b]))
            customBands.append(min(max(signed, CustomEqualizerProfile.gainRange.lowerBound), CustomEqualizerProfile.gainRange.upperBound))
        }

        return DecodedCustomEqualizer(
            presetCount: presetCount,
            bandCount: bandCount,
            presetCurves: curves,
            customBands: customBands
        )
    }

    /// Decodes read-only firmware version strings from `DEBUG_BUILD_INFO` (40), `VERSION_INFO` (99),
    /// or `DEBUG_GET_VERSION` (36). Checks for an explicit `R630...` firmware build identifier first;
    /// when `requireModelPrefix` is `false` (dedicated firmware opcodes), falls back to clean null-terminated ASCII.
    public static func decodeFirmwareVersion(
        _ payload: Data,
        requireModelPrefix: Bool = false
    ) -> TelemetryValue<String> {
        guard !payload.isEmpty else { return .unknown }

        // 1. Prefer an explicit Galaxy Buds3 Pro (`R630...`) build string anywhere in the payload.
        let asciiRuns = extractPrintableASCIIRuns(from: payload)
        let pattern = #"R630[A-Za-z0-9]{6,14}"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            for run in asciiRuns {
                let range = NSRange(run.startIndex..<run.endIndex, in: run)
                if let match = regex.firstMatch(in: run, options: [], range: range),
                   let swiftRange = Range(match.range, in: run) {
                    return .known(String(run[swiftRange]))
                }
            }
        }

        guard !requireModelPrefix else { return .unknown }

        // 2. Dedicated firmware opcodes: accept clean printable null-terminated ASCII (ignoring debug tags like `+EB...`).
        let nonNullBytes = payload.prefix { $0 != 0x00 }
        if !nonNullBytes.isEmpty,
           let rawString = String(data: nonNullBytes, encoding: .utf8) {
            let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               !trimmed.hasPrefix("+"),
               trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) {
                return .known(trimmed)
            }
        }

        return .unknown
    }

    private static func extractPrintableASCIIRuns(from data: Data) -> [String] {
        var runs: [String] = []
        var current: [UInt8] = []
        for byte in data {
            if byte >= 0x20 && byte <= 0x7E {
                current.append(byte)
            } else if !current.isEmpty {
                if let str = String(bytes: current, encoding: .ascii) {
                    runs.append(str)
                }
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty, let str = String(bytes: current, encoding: .ascii) {
            runs.append(str)
        }
        return runs
    }

    /// Formats a non-identifying 1-line summary of status/control offsets in `EXTENDED_STATUS_UPDATED` (97)
    /// for redacted diagnostics without exposing identifiers.
    public static func redactedTouchAndStatusSummary(_ payload: Data) -> String? {
        guard payload.count >= 8 else { return nil }
        let base = payload.startIndex
        func byteHex(_ offset: Int) -> String {
            payload.count > offset ? String(format: "%02X", payload[base + offset]) : "--"
        }
        return "EXT97 bytes=\(payload.count) [6]=\(byteHex(6)) [9]=\(byteHex(9)) [10]=\(byteHex(10)) [11]=\(byteHex(11)) [12]=\(byteHex(12)) [21]=\(byteHex(21)) [24]=\(byteHex(24)) [28]=\(byteHex(28)) [42]=\(byteHex(42))"
    }

    private static func decodeBatteryPercent(_ raw: UInt8) -> TelemetryValue<Int> {
        guard raw >= 1 && raw <= 100 else {
            return .unknown
        }
        return .known(Int(raw))
    }

    private static func decodePlacement(_ rawNibble: UInt8) -> PlacementState {
        switch rawNibble {
        case 1: return .wearing
        case 2: return .notWearing
        case 3: return .inCase
        case 4: return .inClosedCase
        default: return .unknown
        }
    }
}
