import Foundation
import Testing
@testable import BudsBar

@Suite("BudsBar Phase 1 Foundation Tests")
struct FoundationTests {
    @Test("Initial device state uses explicit unknown telemetry values")
    func initialDeviceStateUsesExplicitUnknownValues() {
        let state = DeviceState.initial

        #expect(state.model == .unknown)
        #expect(state.deviceName == .unknown)
        #expect(state.connectionState == .disconnected)
        #expect(!state.connectionState.isConnected)
        #expect(state.battery == .unknown)
        #expect(state.battery.leftPercent.value == nil)
        #expect(state.battery.rightPercent.value == nil)
        #expect(state.battery.casePercent.value == nil)
        #expect(state.leftPlacement == .unknown)
        #expect(state.rightPlacement == .unknown)
        #expect(state.firmwareVersion == .unknown)
    }

    @Test("Model detection matches Galaxy Buds3 Pro (SM-R630) only")
    func modelDetectionMatchesGalaxyBuds3ProOnly() {
        #expect(BudsModel.detect(from: "Galaxy Buds3 Pro (1A2B)") == .galaxyBuds3Pro)
        #expect(BudsModel.detect(from: "Dulan's Buds3 Pro") == .galaxyBuds3Pro)
        #expect(BudsModel.detect(from: "SM-R630") == .galaxyBuds3Pro)

        #expect(BudsModel.detect(from: "Galaxy Buds3") == .unknown)
        #expect(BudsModel.detect(from: "Galaxy Buds2 Pro") == .unknown)
        #expect(BudsModel.detect(from: "WH-1000XM6") == .unknown)
    }

    @Test("Buds3 Pro primary service UUID and safety invariants")
    func buds3ProPrimaryServiceUUIDAndSafetyInvariants() {
        #expect(BudsModel.primarySPPServiceUUID == "2e73a4ad-332d-41fc-90e2-16bef06523f2")
        #expect(BudsModel.sppServiceUUIDCandidates.first == BudsModel.primarySPPServiceUUID)

        let capabilities = Buds3ProCapabilities.buds3ProDefault
        #expect(capabilities.model == .galaxyBuds3Pro)
        #expect(!capabilities.firmwareFlashingEnabled)
        #expect(capabilities.supportsReadOnlyFirmwareInfo)
    }

    @Test("SPP framing constants enforce security bounds")
    func sppFramingConstantsEnforceSecurityBounds() {
        #expect(SPPFramingConstants.standardSOM == 0xFD)
        #expect(SPPFramingConstants.standardEOM == 0xDD)
        #expect(SPPFramingConstants.minimumFrameSize == 7)
        #expect(SPPFramingConstants.minimumHeaderSizeField == 3)
        #expect(SPPFramingConstants.maximumHeaderSizeField == 1023)
        #expect(SPPFramingConstants.maximumReceiveBufferBytes == 16_384)
    }

    @Test("DiagnosticsLogger redacts MAC addresses and bounds ring buffer")
    func diagnosticsLoggerRedactsMACAddressesAndBoundsRingBuffer() async {
        let logger = DiagnosticsLogger(maxEntries: 3)

        await logger.log(.info, category: "BT", "Connected to AA:BB:CC:DD:EE:FF")
        await logger.log(.warning, category: "BT", "Retry on 11-22-33-44-55-66")
        await logger.log(.info, category: "BT", "Entry 3")
        await logger.log(.error, category: "BT", "Entry 4")

        let entries = await logger.snapshot()
        #expect(entries.count == 3)
        #expect(entries[0].message == "Retry on [REDACTED-MAC]")
        #expect(entries[1].message == "Entry 3")
        #expect(entries[2].message == "Entry 4")

        let report = await logger.exportRedactedReport()
        #expect(!report.contains("11-22-33-44-55-66"))
        #expect(report.contains("[REDACTED-MAC]"))
    }

    @Test("MockBluetoothTransport handles lifecycle, errors, and concurrent events")
    func mockBluetoothTransportLifecycleAndConcurrency() async throws {
        let transport = MockBluetoothTransport()

        await #expect(throws: TransportError.notConnected) {
            try await transport.send(Data([0xFD, 0x03, 0x00, 0x60, 0x00, 0x00, 0xDD]))
        }

        try await transport.connect(
            deviceAddress: "00:11:22:33:44:55",
            serviceUUIDs: BudsModel.sppServiceUUIDCandidates
        )

        let payload = Data([0x01, 0x02, 0x03])
        try await transport.send(payload)
        await transport.simulateIncomingData(Data([0xFD, 0x03, 0x00, 0x60, 0x00, 0x00, 0xDD]))
        await transport.disconnect()
        await transport.finishEventStream()

        let sent = await transport.sentPayloads
        #expect(sent == [payload])

        var receivedEvents: [TransportEvent] = []
        for await event in transport.events {
            receivedEvents.append(event)
        }

        #expect(receivedEvents.contains(.stateChanged(.connected(deviceName: "Galaxy Buds3 Pro"))))
        #expect(receivedEvents.contains(.receivedData(Data([0xFD, 0x03, 0x00, 0x60, 0x00, 0x00, 0xDD]))))
        #expect(receivedEvents.contains(.stateChanged(.disconnected)))
    }

    @Test("AppStateStore applies immutable snapshots on MainActor")
    @MainActor
    func appStateStoreAppliesImmutableSnapshotsOnMainActor() {
        let store = AppStateStore()
        #expect(store.deviceState == .initial)

        let updated = DeviceState(
            model: .galaxyBuds3Pro,
            deviceName: .known("Galaxy Buds3 Pro"),
            connectionState: .connected(deviceName: "Galaxy Buds3 Pro"),
            battery: BatteryTelemetry(leftPercent: .known(85), rightPercent: .known(90), casePercent: .unknown)
        )
        store.apply(updated)

        #expect(store.deviceState.model == .galaxyBuds3Pro)
        #expect(store.deviceState.battery.leftPercent == .known(85))
        #expect(store.deviceState.battery.casePercent == .unknown)
    }
}
