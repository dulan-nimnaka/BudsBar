import Foundation

/// Output of feeding an incoming RFCOMM byte chunk into `SPPMessageParser`.
public struct SPPParseResult: Sendable, Equatable {
    public let messages: [SPPMessage]
    public let errors: [SPPProtocolError]

    public init(messages: [SPPMessage] = [], errors: [SPPProtocolError] = []) {
        self.messages = messages
        self.errors = errors
    }
}

/// Pure Swift stateful stream parser for Samsung SPP frames (`0xFD`/`0xDD` and SMEP `0xFC`/`0xCC`).
/// Completely decoupled from `IOBluetooth`, enforcing strict length, CRC-16-CCITT, and 16 KiB buffer bounds.
public struct SPPMessageParser: Sendable {
    private var buffer = Data()
    public let maxBufferBytes: Int

    public init(maxBufferBytes: Int = SPPFramingConstants.maximumReceiveBufferBytes) {
        self.maxBufferBytes = max(SPPFramingConstants.minimumFrameSize, maxBufferBytes)
    }

    public var bufferedByteCount: Int {
        buffer.count
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    /// Appends a raw stream chunk and extracts all complete, CRC-verified messages.
    /// Malformed or corrupted frames emit typed diagnostics and resynchronize cleanly at the next SOM byte.
    public mutating func append(_ chunk: Data) -> SPPParseResult {
        guard !chunk.isEmpty else { return SPPParseResult() }

        var messages: [SPPMessage] = []
        var errors: [SPPProtocolError] = []

        if buffer.count + chunk.count > maxBufferBytes {
            buffer.removeAll(keepingCapacity: false)
            errors.append(.bufferOverflow(maxBytes: maxBufferBytes))
            return SPPParseResult(messages: messages, errors: errors)
        }

        buffer.append(chunk)

        while !buffer.isEmpty {
            // 1. Scan forward to the next recognized SOM byte (0xFD or 0xFC).
            guard let somOffset = findNextSOMOffset(in: buffer) else {
                buffer.removeAll(keepingCapacity: false)
                break
            }

            if somOffset > 0 {
                buffer.removeFirst(somOffset)
            }

            // 2. Wait for SOM(1) + Header(2).
            guard buffer.count >= 3 else {
                break
            }

            let base = buffer.startIndex
            let somByte = buffer[base]
            let mode: SPPFramingMode = (somByte == SPPFramingConstants.smepSOM) ? .smep : .standard

            let header = UInt16(buffer[base + 1]) | (UInt16(buffer[base + 2]) << 8)
            let sizeField = Int(header & SPPFramingConstants.headerSizeMask)

            // 3. Validate 10-bit size field (must be at least MsgID(1) + CRC(2) = 3).
            guard sizeField >= SPPFramingConstants.minimumHeaderSizeField,
                  sizeField <= SPPFramingConstants.maximumHeaderSizeField else {
                errors.append(.invalidHeaderSize(sizeField))
                buffer.removeFirst(1)
                continue
            }

            let expectedTotalLength = 1 + 2 + sizeField + 1
            guard buffer.count >= expectedTotalLength else {
                // Partial packet — wait for remaining bytes.
                break
            }

            // 4. Verify EOM delimiter at the declared end of frame.
            let actualEOM = buffer[base + expectedTotalLength - 1]
            guard actualEOM == mode.eom else {
                errors.append(.invalidEOM(expected: mode.eom, actual: actualEOM))
                buffer.removeFirst(1)
                continue
            }

            // 5. Extract fields and verify CRC-16-CCITT before emitting.
            let messageId = buffer[base + 3]
            let payloadLength = sizeField - 3
            let payloadStart = base + 4
            let payloadEnd = payloadStart + payloadLength
            let payload = payloadLength > 0 ? Data(buffer[payloadStart..<payloadEnd]) : Data()

            let crcLow = buffer[payloadEnd]
            let crcHigh = buffer[payloadEnd + 1]
            let actualCRC = UInt16(crcLow) | (UInt16(crcHigh) << 8)
            let expectedCRC = CRC16.ccitt(messageId: messageId, payload: payload)

            guard actualCRC == expectedCRC else {
                errors.append(.crcMismatch(expected: expectedCRC, actual: actualCRC))
                buffer.removeFirst(1)
                continue
            }

            let isResponse = (header & SPPFramingConstants.headerResponseBit) != 0
            let isFragment = (header & SPPFramingConstants.headerFragmentBit) != 0

            messages.append(
                SPPMessage(
                    messageId: messageId,
                    type: isResponse ? .response : .request,
                    payload: payload,
                    isFragment: isFragment,
                    framingMode: mode
                )
            )
            buffer.removeFirst(expectedTotalLength)
        }

        return SPPParseResult(messages: messages, errors: errors)
    }

    private func findNextSOMOffset(in data: Data) -> Int? {
        for (offset, byte) in data.enumerated() {
            if byte == SPPFramingConstants.standardSOM || byte == SPPFramingConstants.smepSOM {
                return offset
            }
        }
        return nil
    }
}
