import Foundation

/// Decoded telemetry snapshot extracted from a Samsung `STATUS_UPDATED` (96)
/// or `EXTENDED_STATUS_UPDATED` (97) payload for Galaxy Buds3 Pro (SM-R630).
public struct DecodedStatusTelemetry: Sendable, Equatable {
    public let revision: TelemetryValue<Int>
    public let battery: BatteryTelemetry
    public let leftPlacement: PlacementState
    public let rightPlacement: PlacementState
    public let isCoupled: TelemetryValue<Bool>

    public init(
        revision: TelemetryValue<Int> = .unknown,
        battery: BatteryTelemetry = .unknown,
        leftPlacement: PlacementState = .unknown,
        rightPlacement: PlacementState = .unknown,
        isCoupled: TelemetryValue<Bool> = .unknown
    ) {
        self.revision = revision
        self.battery = battery
        self.leftPlacement = leftPlacement
        self.rightPlacement = rightPlacement
        self.isCoupled = isCoupled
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
            isCoupled: .known(isCoupled)
        )
    }

    /// Decodes `EXTENDED_STATUS_UPDATED` (MsgID 97 / 0x61) payload for Galaxy Buds3 Pro (SM-R630).
    /// Core monitoring offsets:
    /// `[0]` revision, `[2]` batteryL, `[3]` batteryR, `[4]` isCoupled,
    /// `[6]` placement (hi nibble L, lo nibble R), `[7]` batteryCase,
    /// optional `[42]` chargingStatus (`bit4` L, `bit2` R, `bit0` Case) when `payload.count >= 43`.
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
            isCoupled: .known(isCoupled)
        )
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
