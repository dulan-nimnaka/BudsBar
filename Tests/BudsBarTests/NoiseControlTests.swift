import Foundation
import Testing
@testable import BudsBar

@Suite("BudsBar Phase 5 Noise Cancellation & Listening Controls Tests")
struct NoiseControlTests {
    @Test("EXTENDED_STATUS_UPDATED decodes all SM-R630 noise-control fields including inverted CallPathControl")
    func extendedStatusDecodesNoiseControlFields() {
        var payload = Data(repeating: 0, count: 57)
        payload[0] = 2       // revision
        payload[2] = 90      // batL
        payload[3] = 85      // batR
        payload[4] = 1       // coupled
        payload[6] = 0x11    // wearing both
        payload[7] = 70      // batCase
        payload[12] = 3      // Adaptive
        payload[23] = 2      // Ambient volume = 2
        payload[24] = 4      // ANC level = 4 (max of 0...4)
        payload[26] = 1      // Detect conversations ON
        payload[27] = 2      // Duration = 15s (2)
        payload[28] = 1      // NC with one earbud ON
        payload[29] = 1      // Ambient custom ON
        payload[30] = 0x21   // Custom Left=2, Right=1
        payload[31] = 2      // Tone = Clear (2)
        payload[33] = 1      // Sidetone ON
        payload[34] = 0      // CallPathControl inverted: 0 => ambientDuringCalls = true
        payload[44] = 1      // Extra high ambient ON

        let decoded = DeviceTelemetryDecoder.decodeExtendedStatusUpdated(payload)
        let nc = decoded?.noiseControl

        #expect(nc != nil)
        #expect(nc?.mode == .known(.adaptive))
        #expect(nc?.ambientVolume == .known(2))
        #expect(nc?.ancLevel == .known(4))
        #expect(nc?.detectConversations == .known(true))
        #expect(nc?.detectConversationsDuration == .known(.seconds15))
        #expect(nc?.noiseControlsWithOneEarbud == .known(true))
        #expect(nc?.ambientCustomEnabled == .known(true))
        #expect(nc?.ambientCustomLeft == .known(2))
        #expect(nc?.ambientCustomRight == .known(1))
        #expect(nc?.ambientCustomTone == .known(.clear))
        #expect(nc?.sidetone == .known(true))
        #expect(nc?.ambientDuringCalls == .known(true))
        #expect(nc?.extraHighAmbient == .known(true))

        // Short payload leaves absent offsets explicitly .unknown
        let shortPayload = Data(payload.prefix(13))
        let shortNC = DeviceTelemetryDecoder.decodeExtendedStatusUpdated(shortPayload)?.noiseControl
        #expect(shortNC?.mode == .known(.adaptive))
        #expect(shortNC?.ancLevel == .unknown)
        #expect(shortNC?.detectConversations == .unknown)
        #expect(shortNC?.extraHighAmbient == .unknown)
    }

    @Test("NoiseControlCommands encode valid SM-R630 payloads, clamp bounds, and pass validator")
    func noiseControlCommandBuildersClampAndValidate() throws {
        let modeMsg = NoiseControlCommands.setMode(.adaptive)
        #expect(modeMsg.messageId == SamsungMessageID.noiseControls.rawValue)
        #expect(modeMsg.payload == Data([3]))
        try SamsungProtocolValidator.validateOutgoing(modeMsg)

        // Clamp ANC strength out-of-range inputs to 0...4
        #expect(NoiseControlCommands.setAncLevel(99).payload == Data([4]))
        #expect(NoiseControlCommands.setAncLevel(-5).payload == Data([0]))
        try SamsungProtocolValidator.validateOutgoing(NoiseControlCommands.setAncLevel(3))

        // Clamp ambient volume to 0...2
        #expect(NoiseControlCommands.setAmbientVolume(10).payload == Data([2]))
        #expect(NoiseControlCommands.setAmbientVolume(-1).payload == Data([0]))

        // Inverted polarity on SET_CALL_PATH_CONTROL (110): true -> 0, false -> 1
        #expect(NoiseControlCommands.setAmbientDuringCalls(true).payload == Data([0]))
        #expect(NoiseControlCommands.setAmbientDuringCalls(false).payload == Data([1]))
        try SamsungProtocolValidator.validateOutgoing(NoiseControlCommands.setAmbientDuringCalls(true))

        // Customize ambient sound clamps per-side levels
        let customMsg = NoiseControlCommands.setCustomizeAmbient(enabled: true, left: 5, right: -2, tone: .clear)
        #expect(customMsg.messageId == SamsungMessageID.customizeAmbientSound.rawValue)
        #expect(customMsg.payload == Data([1, 2, 0, 2]))
        try SamsungProtocolValidator.validateOutgoing(customMsg)

        // All remaining toggles pass outgoing validator
        try SamsungProtocolValidator.validateOutgoing(NoiseControlCommands.setExtraHighAmbient(true))
        try SamsungProtocolValidator.validateOutgoing(NoiseControlCommands.setDetectConversations(true))
        try SamsungProtocolValidator.validateOutgoing(NoiseControlCommands.setDetectConversationsDuration(.seconds10))
        try SamsungProtocolValidator.validateOutgoing(NoiseControlCommands.setNoiseControlsWithOneEarbud(true))
        try SamsungProtocolValidator.validateOutgoing(NoiseControlCommands.setSidetone(true))
    }

    @Test("DeviceMonitor sends framed noise-control commands, reacts to push updates, and resets on disconnect")
    func deviceMonitorNoiseControlRoundTripAndDisconnectReset() async throws {
        let transport = MockBluetoothTransport()
        let buds = DiscoveredBluetoothDevice(
            name: "Galaxy Buds3 Pro (1A2B)",
            address: "AA:BB:CC:DD:EE:FF",
            model: .galaxyBuds3Pro,
            isConnected: false
        )
        let btManager = BluetoothManager(
            discovery: MockDeviceDiscovery(status: .authorized, devices: [buds]),
            transport: transport,
            logger: DiagnosticsLogger(),
            connectionPolicy: ConnectionPolicy(attemptTimeout: .milliseconds(80), maxRetryAttempts: 0, retryBaseDelay: .milliseconds(10))
        )
        let monitor = DeviceMonitor(
            bluetoothManager: btManager,
            logger: DiagnosticsLogger(),
            commandTimeout: .milliseconds(80)
        )

        // Writes while disconnected must fail with TransportError.notConnected
        await #expect(throws: TransportError.notConnected) {
            try await monitor.setNoiseControlMode(.anc)
        }

        await monitor.start()
        try await btManager.connect(to: buds)
        try await Task.sleep(for: .milliseconds(25))

        // Send ANC mode + ANC strength + Detect Conversations
        try await monitor.setNoiseControlMode(.anc)
        try await monitor.setAncLevel(3)
        try await monitor.setDetectConversations(true)

        let liveAfterWrites = await monitor.snapshotState()
        #expect(liveAfterWrites.noiseControl.mode == .known(.anc))
        #expect(liveAfterWrites.noiseControl.ancLevel == .known(3))
        #expect(liveAfterWrites.noiseControl.detectConversations == .known(true))

        // Verify valid CRC-framed SPP packets were transmitted on MockBluetoothTransport
        let sentRaw = await transport.sentPayloads
        var parser = SPPMessageParser()
        let parsedSent = sentRaw.flatMap { parser.append($0).messages }
        #expect(parsedSent.contains { $0.messageId == SamsungMessageID.noiseControls.rawValue && $0.payload == Data([1]) })
        #expect(parsedSent.contains { $0.messageId == SamsungMessageID.noiseReductionLevel.rawValue && $0.payload == Data([3]) })
        #expect(parsedSent.contains { $0.messageId == SamsungMessageID.setDetectConversations.rawValue && $0.payload == Data([1]) })

        // Earbud pushes NOISE_CONTROLS_UPDATE (119) -> Ambient (2)
        let pushFrame = try SPPMessageEncoder.encode(
            SPPMessage(
                messageId: SamsungMessageID.noiseControlsUpdate.rawValue,
                type: .response,
                payload: Data([NoiseControlMode.ambient.rawValue])
            )
        )
        await transport.simulateIncomingData(pushFrame)
        try await Task.sleep(for: .milliseconds(30))

        let liveAfterPush = await monitor.snapshotState()
        #expect(liveAfterPush.noiseControl.mode == .known(.ambient))
        #expect(liveAfterPush.noiseControl.ancLevel == .known(3))

        // Hardware id=66 ACK reconciles true active mode if earbuds reject an ANC switch (e.g., 1-earbud ANC off -> 78 02).
        try await monitor.setNoiseControlMode(.anc)
        #expect(await monitor.snapshotState().noiseControl.mode == .known(.anc))
        let ackRejectedAnc = try SPPMessageEncoder.encode(
            SPPMessage(
                messageId: SamsungMessageID.ack.rawValue,
                type: .response,
                payload: Data([SamsungMessageID.noiseControls.rawValue, NoiseControlMode.ambient.rawValue])
            )
        )
        await transport.simulateIncomingData(ackRejectedAnc)
        try await Task.sleep(for: .milliseconds(30))
        #expect(await monitor.snapshotState().noiseControl.mode == .known(.ambient))

        // Disconnect must reset noiseControl back to .unknown
        await btManager.disconnect()
        try await Task.sleep(for: .milliseconds(30))
        #expect(await monitor.snapshotState().noiseControl == .unknown)

        await monitor.stop()
        await btManager.stop()
    }
}
