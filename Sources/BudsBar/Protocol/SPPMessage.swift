import Foundation

/// Verified wire-level framing constants and security allocation bounds
/// for the Samsung Galaxy Buds3 Pro (SM-R630) SPP protocol.
public enum SPPFramingConstants: Sendable {
    public static let standardSOM: UInt8 = 0xFD
    public static let standardEOM: UInt8 = 0xDD
    public static let smepSOM: UInt8 = 0xFC
    public static let smepEOM: UInt8 = 0xCC

    /// Minimum valid standard frame: SOM(1) + Header(2) + MsgID(1) + CRC(2) + EOM(1).
    public static let minimumFrameSize: Int = 7
    /// Minimum header size field: MsgID(1) + CRC(2).
    public static let minimumHeaderSizeField: Int = 3
    /// Maximum 10-bit header size field (0x03FF).
    public static let maximumHeaderSizeField: Int = 1023
    /// Maximum payload bytes that fit inside the 10-bit header size field (1023 - 1 - 2).
    public static let maximumPayloadBytes: Int = 1020
    /// Hard ceiling on the rolling incoming stream buffer to prevent OOM/DoS.
    public static let maximumReceiveBufferBytes: Int = 16_384

    public static let headerSizeMask: UInt16 = 0x03FF
    public static let headerResponseBit: UInt16 = 0x1000
    public static let headerFragmentBit: UInt16 = 0x2000
}

public enum SPPFramingMode: Sendable, Equatable {
    case standard
    case smep

    public var som: UInt8 {
        switch self {
        case .standard: return SPPFramingConstants.standardSOM
        case .smep: return SPPFramingConstants.smepSOM
        }
    }

    public var eom: UInt8 {
        switch self {
        case .standard: return SPPFramingConstants.standardEOM
        case .smep: return SPPFramingConstants.smepEOM
        }
    }
}

public enum SPPMessageType: Sendable, Equatable {
    case request
    case response
}

/// Typed protocol errors emitted during encoding, validation, stream parsing, or command queueing.
public enum SPPProtocolError: Error, Sendable, Equatable {
    case payloadTooLarge(Int)
    case invalidHeaderSize(Int)
    case invalidEOM(expected: UInt8, actual: UInt8)
    case crcMismatch(expected: UInt16, actual: UInt16)
    case bufferOverflow(maxBytes: Int)
    case unsupportedOutgoingMessageId(UInt8)
    case fotaCommandBlocked(UInt8)
    case timeout
    case cancelled
}

/// Decoded or outgoing Samsung SPP message decoupled from raw byte framing.
public struct SPPMessage: Sendable, Equatable {
    public let messageId: UInt8
    public let type: SPPMessageType
    public let payload: Data
    public let isFragment: Bool
    public let framingMode: SPPFramingMode

    public init(
        messageId: UInt8,
        type: SPPMessageType = .request,
        payload: Data = Data(),
        isFragment: Bool = false,
        framingMode: SPPFramingMode = .standard
    ) {
        self.messageId = messageId
        self.type = type
        self.payload = payload
        self.isFragment = isFragment
        self.framingMode = framingMode
    }
}

/// Encodes `SPPMessage` values into bounded Samsung SPP wire frames with CRC-16-CCITT.
public enum SPPMessageEncoder: Sendable {
    public static func encode(_ message: SPPMessage) throws -> Data {
        guard message.payload.count <= SPPFramingConstants.maximumPayloadBytes else {
            throw SPPProtocolError.payloadTooLarge(message.payload.count)
        }

        let sizeField = UInt16(1 + message.payload.count + 2)
        var header = sizeField & SPPFramingConstants.headerSizeMask
        if message.type == .response {
            header |= SPPFramingConstants.headerResponseBit
        }
        if message.isFragment {
            header |= SPPFramingConstants.headerFragmentBit
        }

        let crc = CRC16.ccitt(messageId: message.messageId, payload: message.payload)

        var frame = Data(capacity: SPPFramingConstants.minimumFrameSize + message.payload.count)
        frame.append(message.framingMode.som)
        frame.append(UInt8(header & 0xFF))
        frame.append(UInt8((header >> 8) & 0xFF))
        frame.append(message.messageId)
        frame.append(message.payload)
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        frame.append(message.framingMode.eom)
        return frame
    }
}
