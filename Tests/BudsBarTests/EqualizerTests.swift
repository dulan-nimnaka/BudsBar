import Foundation
import Testing
@testable import BudsBar

@Suite("BudsBar Phase 6 Equalizer & Sound Settings Tests")
struct EqualizerTests {
    @Test("EqualizerCommands encode 0-based/1-based presets and signed 9-band custom gains")
    func equalizerCommandsEncodeAndValidate() throws {
        let bassZeroBased = EqualizerCommands.setPreset(.bassBoost, useOneBasedWireIndex: false)
        #expect(bassZeroBased.messageId == SamsungMessageID.equalizer.rawValue)
        #expect(bassZeroBased.payload == Data([1]))
        try SamsungProtocolValidator.validateOutgoing(bassZeroBased)

        let customOneBased = EqualizerCommands.setPreset(.custom, useOneBasedWireIndex: true)
        #expect(customOneBased.payload == Data([7]))
        try SamsungProtocolValidator.validateOutgoing(customOneBased)

        // Signed gains with out-of-range values clamped to -10...10 and padded to 9 bands
        let customBandsMsg = EqualizerCommands.setCustomBands([-15, -3, 0, 4, 12])
        #expect(customBandsMsg.messageId == SamsungMessageID.customEqualizeSend.rawValue)
        #expect(customBandsMsg.payload.count == 10)
        #expect(customBandsMsg.payload[0] == 9)
        #expect(Int8(bitPattern: customBandsMsg.payload[1]) == -10)
        #expect(Int8(bitPattern: customBandsMsg.payload[2]) == -3)
        #expect(Int8(bitPattern: customBandsMsg.payload[3]) == 0)
        #expect(Int8(bitPattern: customBandsMsg.payload[4]) == 4)
        #expect(Int8(bitPattern: customBandsMsg.payload[5]) == 10)
        #expect(Int8(bitPattern: customBandsMsg.payload[6]) == 0)
        try SamsungProtocolValidator.validateOutgoing(customBandsMsg)

        try SamsungProtocolValidator.validateOutgoing(EqualizerCommands.requestCustomEqualizerData())
        try SamsungProtocolValidator.validateOutgoing(EqualizerCommands.resetToDefaults())
    }

    @Test("CUSTOM_EQUALIZE_RECV decodes preset curves and signed 9-band custom gains safely")
    func customEqualizerRecvDecoding() {
        // presetCount = 2 (Normal omitted + 1 curve), bandCount = 9
        var payload = Data([2, 9])
        // 1 preset curve (Bass Boost example)
        let bassCurve: [Int8] = [6, 5, 3, 1, 0, 0, 0, 1, 2]
        payload.append(contentsOf: bassCurve.map { UInt8(bitPattern: $0) })
        // 9 custom band gains including negative values
        let customGains: [Int8] = [-10, -5, -2, 0, 2, 4, 6, 8, 10]
        payload.append(contentsOf: customGains.map { UInt8(bitPattern: $0) })

        let decoded = DeviceTelemetryDecoder.decodeCustomEqualizerData(payload)
        #expect(decoded != nil)
        #expect(decoded?.presetCount == 2)
        #expect(decoded?.bandCount == 9)
        #expect(decoded?.presetCurves.count == 2) // flat Normal + bassCurve
        #expect(decoded?.presetCurves[0] == Array(repeating: 0, count: 9))
        #expect(decoded?.presetCurves[1] == [6, 5, 3, 1, 0, 0, 0, 1, 2])
        #expect(decoded?.customBands == [-10, -5, -2, 0, 2, 4, 6, 8, 10])

        // Truncated or invalid payloads return nil safely
        #expect(DeviceTelemetryDecoder.decodeCustomEqualizerData(Data([2, 9, 1, 2])) == nil)
        #expect(DeviceTelemetryDecoder.decodeCustomEqualizerData(Data([0, 9])) == nil)
    }

    @Test("EqualizerProfileStore persists, updates, deletes, and resets custom profiles")
    func equalizerProfileStorePersistence() {
        let suiteName = "com.budsbar.tests.eq.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let store = EqualizerProfileStore(defaults: isolatedDefaults)
        #expect(store.loadProfiles().isEmpty)

        let profile = CustomEqualizerProfile(name: "Studio Vocal", bands: [-2, -1, 0, 2, 4, 4, 2, 0, -1])
        store.saveProfile(profile)
        #expect(store.loadProfiles() == [profile])

        // Update existing profile by ID
        let updated = CustomEqualizerProfile(id: profile.id, name: "Studio Vocal v2", bands: [0, 0, 1, 3, 5, 5, 3, 1, 0])
        store.saveProfile(updated)
        #expect(store.loadProfiles() == [updated])

        // Delete & reset
        store.deleteProfile(id: profile.id)
        #expect(store.loadProfiles().isEmpty)

        store.saveProfile(profile)
        store.resetAll()
        #expect(store.loadProfiles().isEmpty)
    }

    @Test("DeviceMonitor tracks DSP acknowledgement honestly and resets equalizer on disconnect")
    func deviceMonitorEqualizerAcknowledgementAndDisconnectReset() async throws {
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

        // Disconnected write fails cleanly
        await #expect(throws: TransportError.notConnected) {
            try await monitor.setEqualizerPreset(.dynamic)
        }

        await monitor.start()
        try await btManager.connect(to: buds)
        try await Task.sleep(for: .milliseconds(20))

        // Before earbud acknowledges, lastDSPCommandAcknowledged must remain false
        try await monitor.applyCustomEqualizer(bands: [-4, -2, 0, 2, 4, 3, 1, 0, -1])
        let pending = await monitor.snapshotState().equalizer
        #expect(pending.engineKind == .samsungEarbudDSP)
        #expect(pending.activePreset == .known(.custom))
        #expect(pending.customBands == .known([-4, -2, 0, 2, 4, 3, 1, 0, -1]))
        #expect(!pending.lastDSPCommandAcknowledged)

        // Simulate earbud RESP (81) acknowledgement -> lastDSPCommandAcknowledged flips to true
        let ackFrame = try SPPMessageEncoder.encode(
            SPPMessage(messageId: SamsungMessageID.resp.rawValue, type: .response, payload: Data([0]))
        )
        await transport.simulateIncomingData(ackFrame)
        try await Task.sleep(for: .milliseconds(25))

        let confirmed = await monitor.snapshotState().equalizer
        #expect(confirmed.lastDSPCommandAcknowledged)

        // Disconnect resets equalizer state back to .unknown
        await btManager.disconnect()
        try await Task.sleep(for: .milliseconds(25))
        #expect(await monitor.snapshotState().equalizer == .unknown)

        await monitor.stop()
        await btManager.stop()
    }

    @Test("DeviceMonitor confirms direct EQUALIZER and CUSTOM_EQUALIZE_SEND response frames")
    func deviceMonitorConfirmsDirectEqualizerResponses() async throws {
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

        await monitor.start()
        try await btManager.connect(to: buds)
        try await Task.sleep(for: .milliseconds(20))

        try await monitor.setEqualizerPreset(.bassBoost)
        #expect(await !monitor.snapshotState().equalizer.lastDSPCommandAcknowledged)

        let directEqResp = try SPPMessageEncoder.encode(
            SPPMessage(messageId: SamsungMessageID.equalizer.rawValue, type: .response, payload: Data([0]))
        )
        await transport.simulateIncomingData(directEqResp)
        try await Task.sleep(for: .milliseconds(25))
        #expect(await monitor.snapshotState().equalizer.lastDSPCommandAcknowledged)

        try await monitor.applyCustomEqualizer(bands: [3, 2, 1, 0, -1, 0, 1, 2, 3])
        #expect(await !monitor.snapshotState().equalizer.lastDSPCommandAcknowledged)

        let directCustomResp = try SPPMessageEncoder.encode(
            SPPMessage(messageId: SamsungMessageID.customEqualizeSend.rawValue, type: .response, payload: Data([0]))
        )
        await transport.simulateIncomingData(directCustomResp)
        try await Task.sleep(for: .milliseconds(25))
        #expect(await monitor.snapshotState().equalizer.lastDSPCommandAcknowledged)

        // Live SM-R630 hardware ack id=66 (0x42) confirms pending EQ command while blocked outgoing.
        #expect(!SamsungProtocolValidator.allowedOutgoingMessageIDs.contains(SamsungMessageID.ack.rawValue))
        try await monitor.setEqualizerPreset(.dynamic)
        #expect(await !monitor.snapshotState().equalizer.lastDSPCommandAcknowledged)

        let universalAck = try SPPMessageEncoder.encode(
            SPPMessage(
                messageId: SamsungMessageID.ack.rawValue,
                type: .response,
                payload: Data([SamsungMessageID.equalizer.rawValue, EqualizerPreset.dynamic.rawValue])
            )
        )
        await transport.simulateIncomingData(universalAck)
        try await Task.sleep(for: .milliseconds(25))
        #expect(await monitor.snapshotState().equalizer.activePreset == .known(.dynamic))
        #expect(await monitor.snapshotState().equalizer.lastDSPCommandAcknowledged)

        await monitor.stop()
        await btManager.stop()
    }
}
