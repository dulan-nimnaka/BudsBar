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
    /// Hard ceiling on the rolling incoming stream buffer to prevent OOM/DoS.
    public static let maximumReceiveBufferBytes: Int = 16_384
}

public enum SPPMessageType: Sendable, Equatable {
    case request
    case response
}

/// Decoded or outgoing Samsung SPP message decoupled from raw byte framing.
public struct SPPMessage: Sendable, Equatable {
    public let messageId: UInt8
    public let type: SPPMessageType
    public let payload: Data
    public let isFragment: Bool

    public init(
        messageId: UInt8,
        type: SPPMessageType = .request,
        payload: Data = Data(),
        isFragment: Bool = false
    ) {
        self.messageId = messageId
        self.type = type
        self.payload = payload
        self.isFragment = isFragment
    }
}
