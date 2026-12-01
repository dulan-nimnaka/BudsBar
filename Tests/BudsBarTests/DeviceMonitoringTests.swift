import Foundation
import Testing
@testable import BudsBar

@Suite("BudsBar Phase 4 Device Monitoring & Firmware Info Tests")
struct DeviceMonitoringTests {
    @Test("STATUS_UPDATED decodes battery, placement, charging bits, and explicit unknowns")
    func statusUpdatedDecoding() {
        // [0] rev=2, [1] batL=85, [2] batR=90, [3] coupled=1, [4] main=0,
        // [5] placement: L=wearing(1), R=inCase(3) -> 0x13, [6] batCase=60,
        // [7] charging: L=false(0), R=true(0x04), Case=true(0x01) -> 0x05
        let fullPayload = Data([2, 85, 90, 1, 0, 0x13, 60, 0x05])
        let decoded = DeviceTelemetryDecoder.decodeStatusUpdated(fullPayload)

        #expect(decoded != nil)
        #expect(decoded?.revision == .known(2))
        #expect(decoded?.battery.leftPercent == .known(85))
        #expect(decoded?.battery.rightPercent == .known(90))
        #expect(decoded?.battery.casePercent == .known(60))
        #expect(decoded?.battery.isLeftCharging == .known(false))
        #expect(decoded?.battery.isRightCharging == .known(true))
        #expect(decoded?.battery.isCaseCharging == .known(true))
        #expect(decoded?.leftPlacement == .wearing)
        #expect(decoded?.rightPlacement == .inCase)
        #expect(decoded?.isCoupled == .known(true))

        // Short 7-byte payload with sentinel 0 (disconnected L) and 0xFF (closed case)
        let shortPayload = Data([2, 0, 75, 0, 0, 0x01, 0xFF])
        let shortDecoded = DeviceTelemetryDecoder.decodeStatusUpdated(shortPayload)
        #expect(shortDecoded?.battery.leftPercent == .unknown)
        #expect(shortDecoded?.battery.rightPercent == .known(75))
        #expect(shortDecoded?.battery.casePercent == .unknown)
        #expect(shortDecoded?.battery.isLeftCharging == .unknown)
        #expect(shortDecoded?.battery.isRightCharging == .unknown)
        #expect(shortDecoded?.battery.isCaseCharging == .unknown)
        #expect(shortDecoded?.leftPlacement == .unknown)
        #expect(shortDecoded?.rightPlacement == .wearing)

        // Malformed < 7 byte payload returns nil
        #expect(DeviceTelemetryDecoder.decodeStatusUpdated(Data([1, 2, 3])) == nil)
    }

    @Test("EXTENDED_STATUS_UPDATED decodes SM-R630 57-byte payload and byte 42 charging status")
    func extendedStatusUpdatedDecoding() {
        var payload = Data(repeating: 0, count: 57)
        payload[0] = 2      // revision
        payload[2] = 92     // batteryL
        payload[3] = 88     // batteryR
        payload[4] = 1      // isCoupled
        payload[6] = 0x11   // L=wearing, R=wearing
        payload[7] = 100    // batteryCase
        payload[42] = 0x10  // Left charging bit4 set

        let decoded = DeviceTelemetryDecoder.decodeExtendedStatusUpdated(payload)
        #expect(decoded != nil)
        #expect(decoded?.battery.leftPercent == .known(92))
        #expect(decoded?.battery.rightPercent == .known(88))
        #expect(decoded?.battery.casePercent == .known(100))
        #expect(decoded?.battery.isLeftCharging == .known(true))
        #expect(decoded?.battery.isRightCharging == .known(false))
        #expect(decoded?.battery.isCaseCharging == .known(false))
        #expect(decoded?.leftPlacement == .wearing)
        #expect(decoded?.rightPlacement == .wearing)

        // Payload shorter than 43 bytes keeps charging status explicitly unknown
        let partial = Data(payload.prefix(20))
        let partialDecoded = DeviceTelemetryDecoder.decodeExtendedStatusUpdated(partial)
        #expect(partialDecoded?.battery.leftPercent == .known(92))
        #expect(partialDecoded?.battery.isLeftCharging == .unknown)
        #expect(partialDecoded?.battery.isRightCharging == .unknown)
        #expect(partialDecoded?.battery.isCaseCharging == .unknown)

        // Malformed < 8 bytes returns nil
        #expect(DeviceTelemetryDecoder.decodeExtendedStatusUpdated(Data([1, 2, 3, 4])) == nil)
    }

    @Test("Firmware decoder and FirmwareInfoService enforce read-only safety and unknown handling")
    func firmwareDecodingAndReadOnlyService() {
        #expect(
            DeviceTelemetryDecoder.decodeFirmwareVersion(Data("R630XXU0AZG2\0\0".utf8))
                == .known("R630XXU0AZG2")
        )
        #expect(DeviceTelemetryDecoder.decodeFirmwareVersion(Data()) == .unknown)
        #expect(DeviceTelemetryDecoder.decodeFirmwareVersion(Data([0x00, 0x01, 0xFF])) == .unknown)

        let service = FirmwareInfoService()
        let upToDate = service.evaluate(
            installedVersion: .known("R630XXU0AZG2"),
            latestVerifiedVersion: .known("R630XXU0AZG2")
        )
        #expect(!upToDate.updateAvailable)
        #expect(!upToDate.flashingEnabled)

        let updateReady = service.evaluate(
            installedVersion: .known("R630XXU0AYB3"),
            latestVerifiedVersion: .known("R630XXU0AZG2")
        )
        #expect(updateReady.updateAvailable)
        #expect(!updateReady.flashingEnabled)
    }

    @Test("DeviceMonitor decodes live framed telemetry over MockBluetoothTransport and resets to unknown on disconnect")
    func deviceMonitorEndToEndStreamAndDisconnectReset() async throws {
        let transport = MockBluetoothTransport()
        let buds = DiscoveredBluetoothDevice(
            name: "Galaxy Buds3 Pro (1A2B)",
            address: "AA:BB:CC:DD:EE:FF",
            model: .galaxyBuds3Pro,
            isConnected: false
        )
        let discovery = MockDeviceDiscovery(status: .authorized, devices: [buds])
        let fastPolicy = ConnectionPolicy(
            attemptTimeout: .milliseconds(80),
            maxRetryAttempts: 0,
            retryBaseDelay: .milliseconds(10)
        )
        let btManager = BluetoothManager(
            discovery: discovery,
            transport: transport,
            logger: DiagnosticsLogger(),
            connectionPolicy: fastPolicy
        )
        let monitor = DeviceMonitor(
            bluetoothManager: btManager,
            logger: DiagnosticsLogger(),
            commandTimeout: .milliseconds(80)
        )

        await monitor.start()
        try await btManager.connect(to: buds)

        // Feed a real framed EXTENDED_STATUS_UPDATED + DEBUG_BUILD_INFO over mock RFCOMM
        var extPayload = Data(repeating: 0, count: 57)
        extPayload[0] = 2
        extPayload[2] = 77   // L 77%
        extPayload[3] = 82   // R 82%
        extPayload[4] = 1
        extPayload[6] = 0x13 // L wearing, R inCase
        extPayload[7] = 55   // Case 55%
        extPayload[42] = 0x04 // R charging

        let statusFrame = try SPPMessageEncoder.encode(
            SPPMessage(
                messageId: SamsungMessageID.extendedStatusUpdated.rawValue,
                type: .response,
                payload: extPayload
            )
        )
        let fwFrame = try SPPMessageEncoder.encode(
            SPPMessage(
                messageId: SamsungMessageID.debugBuildInfo.rawValue,
                type: .response,
                payload: Data("R630XXU0AZG2".utf8)
            )
        )

        await transport.simulateIncomingData(statusFrame + fwFrame)
        try await Task.sleep(for: .milliseconds(40))

        let live = await monitor.snapshotState()
        #expect(live.connectionState.isConnected)
        #expect(live.battery.leftPercent == .known(77))
        #expect(live.battery.rightPercent == .known(82))
        #expect(live.battery.casePercent == .known(55))
        #expect(live.battery.isRightCharging == .known(true))
        #expect(live.leftPlacement == .wearing)
        #expect(live.rightPlacement == .inCase)
        #expect(live.firmwareVersion == .known("R630XXU0AZG2"))

        // Disconnect must reset all hardware telemetry to .unknown (no stale data).
        await btManager.disconnect()
        try await Task.sleep(for: .milliseconds(40))

        let disconnected = await monitor.snapshotState()
        #expect(!disconnected.connectionState.isConnected)
        #expect(disconnected.battery == .unknown)
        #expect(disconnected.leftPlacement == .unknown)
        #expect(disconnected.rightPlacement == .unknown)
        #expect(disconnected.firmwareVersion == .unknown)

        await monitor.stop()
        await btManager.stop()
    }
}
