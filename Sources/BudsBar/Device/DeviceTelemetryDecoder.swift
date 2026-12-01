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

    public init(
        revision: TelemetryValue<Int> = .unknown,
        battery: BatteryTelemetry = .unknown,
        leftPlacement: PlacementState = .unknown,
        rightPlacement: PlacementState = .unknown,
        isCoupled: TelemetryValue<Bool> = .unknown,
        noiseControl: NoiseControlSettings? = nil
    ) {
        self.revision = revision
        self.battery = battery
        self.leftPlacement = leftPlacement
        self.rightPlacement = rightPlacement
        self.isCoupled = isCoupled
        self.noiseControl = noiseControl
    }
}

/// Pure Swift decoder for verified Samsung Galaxy Buds3 Pro (SM-R630) monitoring messages.
/// Never fabricates or estimates missing telemetry — unavailable or sentinel values always decode to `.unknown`.
public enum DeviceTelemetryDecoder: Sendable {
    /// Decodes `STATUS_UPDATED` (MsgID 96 / 0x60) payload.
    /// Layout (Buds+ and newer, incl. SM-R630):
    /// `[0]` revision, `[1]` batteryL, `[2]` batteryR, `[3]` isCoupled,
    /// `[4]` mainConnection, `[5]` placement (hi nibble L, lo nibble R),
    /// `[6]` batteryCase, optional `[7]` chargingStatus (`bit4` L, `bit2` R, `bit0` Case).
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
            noiseControl: nil
        )
    }

    /// Decodes `EXTENDED_STATUS_UPDATED` (MsgID 97 / 0x61) payload for Galaxy Buds3 Pro (SM-R630).
    /// Monitoring + Noise Control offsets:
    /// `[0]` revision, `[2]` batteryL, `[3]` batteryR, `[4]` isCoupled,
    /// `[6]` placement, `[7]` batteryCase, `[12]` noiseControlMode,
    /// `[23]` ambientVolume, `[24]` ancLevel, `[26]` detectConversations,
    /// `[27]` detectConversationsDuration, `[28]` ncWithOneEarbud,
    /// `[29]` ambientCustomOn, `[30]` ambientCustom L/R nibbles, `[31]` ambientCustomTone,
    /// `[33]` sidetone, `[34]` callPathControl (inverted: 0=on),
    /// `[42]` chargingStatus, `[44]` extraHighAmbient.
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
            noiseControl: noiseSettings
        )
    }

    /// Decodes push-event `NOISE_CONTROLS_UPDATE` (MsgID 119 / 0x77).
    public static func decodeNoiseControlsUpdate(_ payload: Data) -> NoiseControlMode? {
        guard let firstByte = payload.first else { return nil }
        return NoiseControlMode(rawValue: firstByte)
    }

    /// Decodes read-only firmware version strings from `DEBUG_BUILD_INFO` (40) or `VERSION_INFO` (99).
    /// Rejects empty or non-printable payloads as `.unknown`.
    public static func decodeFirmwareVersion(_ payload: Data) -> TelemetryValue<String> {
        guard !payload.isEmpty else { return .unknown }

        // Strip trailing/embedded NUL bytes before UTF-8 decoding.
        let nonNullBytes = payload.prefix { $0 != 0x00 }
        guard !nonNullBytes.isEmpty,
              let rawString = String(data: nonNullBytes, encoding: .utf8) else {
            return .unknown
        }

        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) else {
            return .unknown
        }

        return .known(trimmed)
    }

    /// Samsung SPP reports `0` or values `> 100` (e.g., `0xFF`) when an earbud is disconnected
    /// or the charging case is closed/unreadable. Only `1...100` is treated as a known percentage.
    private static func decodeBatteryPercent(_ raw: UInt8) -> TelemetryValue<Int> {
        guard raw >= 1 && raw <= 100 else {
            return .unknown
        }
        return .known(Int(raw))
    }

    private static func decodePlacement(_ rawNibble: UInt8) -> PlacementState {
        switch rawNibble {
        case 1:
            return .wearing
        case 2:
            return .notWearing
        case 3:
            return .inCase
        case 4:
            return .inClosedCase
        default:
            return .unknown
        }
    }
}
