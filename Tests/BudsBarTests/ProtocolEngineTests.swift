import Foundation
import Testing
@testable import BudsBar

@Suite("BudsBar Phase 3 Protocol Engine Tests")
struct ProtocolEngineTests {
    @Test("CRC-16-CCITT matches standard XMODEM 0x1021 vector")
    func crc16MatchesStandardVector() {
        let standardInput = Data("123456789".utf8)
        #expect(CRC16.ccitt(standardInput) == 0x31C3)

        let combined = CRC16.ccitt(messageId: 0x60, payload: Data([0x01, 0x02, 0x03]))
        let direct = CRC16.ccitt(Data([0x60, 0x01, 0x02, 0x03]))
        #expect(combined == direct)
    }

    @Test("Standard and SMEP frames round-trip with flags intact")
    func standardAndSMEPFramesRoundTrip() throws {
        let standardMsg = SPPMessage(
            messageId: SamsungMessageID.noiseControls.rawValue,
            type: .request,
            payload: Data([0x01]),
            isFragment: false,
            framingMode: .standard
        )
        let smepMsg = SPPMessage(
            messageId: SamsungMessageID.resp.rawValue,
            type: .response,
            payload: Data([0x00, 0x01]),
            isFragment: true,
            framingMode: .smep
        )

        let encodedStandard = try SPPMessageEncoder.encode(standardMsg)
        let encodedSMEP = try SPPMessageEncoder.encode(smepMsg)

        #expect(encodedStandard.first == SPPFramingConstants.standardSOM)
        #expect(encodedStandard.last == SPPFramingConstants.standardEOM)
        #expect(encodedSMEP.first == SPPFramingConstants.smepSOM)
        #expect(encodedSMEP.last == SPPFramingConstants.smepEOM)

        var parser = SPPMessageParser()
        let result = parser.append(encodedStandard + encodedSMEP)

        #expect(result.errors.isEmpty)
        #expect(result.messages == [standardMsg, smepMsg])
        #expect(parser.bufferedByteCount == 0)
    }

    @Test("Parser reassembles partial 1-byte chunks cleanly")
    func parserReassemblesByteByByteStream() throws {
        let msg = SPPMessage(
            messageId: SamsungMessageID.extendedStatusUpdated.rawValue,
            type: .response,
            payload: Data(repeating: 0x5A, count: 16)
        )
        let encoded = try SPPMessageEncoder.encode(msg)

        var parser = SPPMessageParser()
        var decoded: [SPPMessage] = []
        var errors: [SPPProtocolError] = []

        for byte in encoded {
            let step = parser.append(Data([byte]))
            decoded.append(contentsOf: step.messages)
            errors.append(contentsOf: step.errors)
        }

        #expect(errors.isEmpty)
        #expect(decoded == [msg])
        #expect(parser.bufferedByteCount == 0)
    }

    @Test("Parser resynchronizes after garbage, bad CRC, bad EOM, and invalid header size")
    func parserRecoversFromMalformedAndCorruptedFrames() throws {
        let valid = SPPMessage(
            messageId: SamsungMessageID.statusUpdated.rawValue,
            type: .response,
            payload: Data([0x01, 0x50, 0x55])
        )
        let validFrame = try SPPMessageEncoder.encode(valid)

        // 1. Corrupt CRC byte in a copy of validFrame.
        var badCRCFrame = validFrame
        badCRCFrame[badCRCFrame.count - 2] ^= 0xFF

        // 2. Bad EOM delimiter.
        var badEOMFrame = validFrame
        badEOMFrame[badEOMFrame.count - 1] = 0xAA

        // 3. Header size < 3 (0x0002).
        let invalidSizeFrame = Data([0xFD, 0x02, 0x00, 0x60, 0x00, 0x00, 0xDD])

        let stream = Data([0x12, 0x34, 0x56]) + invalidSizeFrame + badEOMFrame + badCRCFrame + validFrame

        var parser = SPPMessageParser()
        let result = parser.append(stream)

        #expect(result.messages == [valid])
        #expect(result.errors.contains(.invalidHeaderSize(2)))
        #expect(result.errors.contains(.invalidEOM(expected: 0xDD, actual: 0xAA)))
        #expect(result.errors.contains { error in
            if case .crcMismatch = error { return true }
            return false
        })
    }

    @Test("Security bounds reject oversized outgoing payloads and >16 KiB incoming floods")
    func securityBoundsRejectOversizedPacketsAndBufferFloods() {
        let oversizedPayload = Data(repeating: 0x41, count: SPPFramingConstants.maximumPayloadBytes + 1)
        let oversizedMessage = SPPMessage(
            messageId: SamsungMessageID.noiseControls.rawValue,
            payload: oversizedPayload
        )

        #expect(throws: SPPProtocolError.payloadTooLarge(SPPFramingConstants.maximumPayloadBytes + 1)) {
            _ = try SPPMessageEncoder.encode(oversizedMessage)
        }

        var parser = SPPMessageParser(maxBufferBytes: SPPFramingConstants.maximumReceiveBufferBytes)
        let flood = Data(repeating: 0xFD, count: SPPFramingConstants.maximumReceiveBufferBytes + 64)
        let result = parser.append(flood)

        #expect(result.messages.isEmpty)
        #expect(result.errors == [.bufferOverflow(maxBytes: SPPFramingConstants.maximumReceiveBufferBytes)])
        #expect(parser.bufferedByteCount == 0)
    }

    @Test("Outgoing validator blocks FOTA flashing opcodes and unverified opcodes")
    func outgoingValidatorBlocksFOTAAndUnknownOpcodes() throws {
        // FOTA_OPEN (187) must be blocked while firmwareFlashingEnabled == false.
        let fotaOpen = SPPMessage(messageId: 187, payload: Data([0x01]))
        #expect(throws: SPPProtocolError.fotaCommandBlocked(187)) {
            try SamsungProtocolValidator.validateOutgoing(fotaOpen)
        }

        // Unverified / invented opcode (0xFE / 254) must be rejected.
        let unknownCmd = SPPMessage(messageId: 254, payload: Data())
        #expect(throws: SPPProtocolError.unsupportedOutgoingMessageId(254)) {
            try SamsungProtocolValidator.validateOutgoing(unknownCmd)
        }

        // Verified SM-R630 command passes validation.
        let noiseCmd = SPPMessage(messageId: SamsungMessageID.noiseControls.rawValue, payload: Data([0x01]))
        try SamsungProtocolValidator.validateOutgoing(noiseCmd)
    }

    @Test("SerialCommandQueue executes in FIFO order, matches responses, handles timeouts and disconnect cancel")
    func serialCommandQueueOrderingResponseTimeoutAndCancel() async throws {
        actor RecordedWrites {
            var ids: [UInt8] = []
            func append(_ id: UInt8) { ids.append(id) }
            func snapshot() -> [UInt8] { ids }
        }

        let writes = RecordedWrites()
        let queue = SerialCommandQueue(defaultTimeout: .milliseconds(60)) { rawFrame in
            var parser = SPPMessageParser()
            let parsed = parser.append(rawFrame)
            if let first = parsed.messages.first {
                await writes.append(first.messageId)
            }
        }

        // 1. Request awaiting response completes when matching incoming message arrives.
        let buildInfoRequest = SPPMessage(messageId: SamsungMessageID.debugBuildInfo.rawValue)
        let buildInfoResponse = SPPMessage(
            messageId: SamsungMessageID.debugBuildInfo.rawValue,
            type: .response,
            payload: Data("R630XXU0AZG2".utf8)
        )

        let task1 = Task {
            try await queue.enqueue(
                buildInfoRequest,
                expectingResponseId: SamsungMessageID.debugBuildInfo.rawValue
            )
        }
        let task2 = Task {
            try await queue.enqueue(
                SPPMessage(messageId: SamsungMessageID.noiseControls.rawValue, payload: Data([0x01]))
            )
        }

        // Allow task1 to transmit before delivering response; task2 must wait behind task1.
        try await Task.sleep(for: .milliseconds(15))
        await queue.handleIncoming(buildInfoResponse)

        let response1 = try await task1.value
        let response2 = try await task2.value

        #expect(response1 == buildInfoResponse)
        #expect(response2 == nil)
        #expect(await writes.snapshot() == [
            SamsungMessageID.debugBuildInfo.rawValue,
            SamsungMessageID.noiseControls.rawValue
        ])

        // 2. Unanswered awaited request times out cleanly.
        await #expect(throws: SPPProtocolError.timeout) {
            _ = try await queue.enqueue(
                SPPMessage(messageId: SamsungMessageID.versionInfo.rawValue),
                expectingResponseId: SamsungMessageID.versionInfo.rawValue,
                timeout: .milliseconds(35)
            )
        }

        // 3. Disconnect cancellation fails pending awaited requests cleanly.
        let pendingTask = Task {
            try await queue.enqueue(
                SPPMessage(messageId: SamsungMessageID.versionInfo.rawValue),
                expectingResponseId: SamsungMessageID.versionInfo.rawValue,
                timeout: .seconds(5)
            )
        }
        try await Task.sleep(for: .milliseconds(15))
        await queue.cancelAll()

        await #expect(throws: SPPProtocolError.cancelled) {
            _ = try await pendingTask.value
        }
    }
}
