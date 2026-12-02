import Foundation
import Testing
@testable import BudsBar

struct MockDeviceDiscovery: DeviceDiscoveryProtocol {
    let status: BluetoothPermissionStatus
    let devices: [DiscoveredBluetoothDevice]

    func permissionStatus() -> BluetoothPermissionStatus {
        status
    }

    func pairedDevices() async -> [DiscoveredBluetoothDevice] {
        devices
    }
}

@Suite("BudsBar Phase 2 Bluetooth Transport & Discovery Tests")
struct BluetoothTransportTests {
    private let fastPolicy = ConnectionPolicy(
        attemptTimeout: .milliseconds(80),
        maxRetryAttempts: 2,
        retryBaseDelay: .milliseconds(15)
    )

    private let sampleBuds3Pro = DiscoveredBluetoothDevice(
        name: "Galaxy Buds3 Pro (A1B2)",
        address: "AA:BB:CC:DD:EE:FF",
        model: .galaxyBuds3Pro,
        isConnected: false
    )

    @Test("DeviceDiscovery filters strictly for Galaxy Buds3 Pro (SM-R630)")
    func deviceDiscoveryFiltersBuds3ProOnly() async {
        let discovery = MockDeviceDiscovery(
            status: .authorized,
            devices: [
                sampleBuds3Pro,
                DiscoveredBluetoothDevice(name: "WH-1000XM6", address: "11:22:33:44:55:66", model: .unknown, isConnected: true),
                DiscoveredBluetoothDevice(name: "Galaxy Buds2 Pro", address: "77:88:99:AA:BB:CC", model: .unknown, isConnected: false)
            ]
        )

        let manager = BluetoothManager(
            discovery: discovery,
            transport: MockBluetoothTransport(),
            logger: DiagnosticsLogger(),
            connectionPolicy: fastPolicy
        )

        let filtered = await manager.refreshPairedDevices()
        #expect(filtered.count == 1)
        #expect(filtered.first?.model == .galaxyBuds3Pro)
        #expect(filtered.first?.name == "Galaxy Buds3 Pro (A1B2)")
    }

    @Test("BluetoothManager rejects discovery and connect when permission is denied")
    func permissionDeniedBlocksConnect() async {
        let discovery = MockDeviceDiscovery(status: .denied, devices: [sampleBuds3Pro])
        let manager = BluetoothManager(
            discovery: discovery,
            transport: MockBluetoothTransport(),
            logger: DiagnosticsLogger(),
            connectionPolicy: fastPolicy
        )

        let devices = await manager.refreshPairedDevices()
        #expect(devices.isEmpty)

        await #expect(throws: TransportError.permissionDenied) {
            try await manager.connect(to: sampleBuds3Pro)
        }
    }

    @Test("BluetoothConnection retries transient channelBusy and succeeds")
    func connectionRetriesChannelBusyAndRecovers() async throws {
        let transport = MockBluetoothTransport()
        await transport.queueConnectErrors([.channelBusy, .channelBusy])
        let logger = DiagnosticsLogger()
        let connection = BluetoothConnection(transport: transport, logger: logger, policy: fastPolicy)

        try await connection.connect(deviceAddress: "AA:BB:CC:DD:EE:FF")

        #expect(await connection.isConnected())
        #expect(await transport.connectCallCount == 3)

        // Verify logged MAC address was automatically redacted.
        let report = await logger.exportRedactedReport()
        #expect(!report.contains("AA:BB:CC:DD:EE:FF"))
        #expect(report.contains("[REDACTED-MAC]"))
    }

    @Test("BluetoothConnection does not retry non-retryable serviceNotFound error")
    func nonRetryableErrorStopsImmediately() async {
        let transport = MockBluetoothTransport()
        await transport.queueConnectErrors([.serviceNotFound])
        let connection = BluetoothConnection(transport: transport, logger: DiagnosticsLogger(), policy: fastPolicy)

        await #expect(throws: TransportError.serviceNotFound) {
            try await connection.connect(deviceAddress: "AA:BB:CC:DD:EE:FF")
        }
        #expect(await transport.connectCallCount == 1)
    }

    @Test("BluetoothConnection enforces per-attempt watchdog timeout")
    func connectionEnforcesAttemptTimeout() async {
        let transport = MockBluetoothTransport()
        await transport.setConnectDelay(.milliseconds(250))

        let noRetryPolicy = ConnectionPolicy(
            attemptTimeout: .milliseconds(40),
            maxRetryAttempts: 0,
            retryBaseDelay: .milliseconds(10)
        )
        let connection = BluetoothConnection(transport: transport, logger: DiagnosticsLogger(), policy: noRetryPolicy)

        await #expect(throws: TransportError.timeout) {
            try await connection.connect(deviceAddress: "AA:BB:CC:DD:EE:FF")
        }
        #expect(await !connection.isConnected())
    }

    @Test("BluetoothManager auto-reconnects after unexpected drop and forwards incoming bytes")
    func unexpectedDisconnectTriggersAutoReconnect() async throws {
        let transport = MockBluetoothTransport()
        let discovery = MockDeviceDiscovery(status: .authorized, devices: [sampleBuds3Pro])
        let manager = BluetoothManager(
            discovery: discovery,
            transport: transport,
            logger: DiagnosticsLogger(),
            connectionPolicy: fastPolicy
        )

        try await manager.connect(to: sampleBuds3Pro)
        #expect(await transport.connectCallCount == 1)
        #expect(await manager.snapshotState().connectionState.isConnected)
        // Battery must remain explicitly unknown in Phase 2 (no fabricated data).
        #expect(await manager.snapshotState().battery == .unknown)

        // Verify incoming RFCOMM bytes are forwarded cleanly to manager.incomingData.
        let expectedFrame = Data([0xFD, 0x03, 0x00, 0x60, 0x00, 0x00, 0xDD])
        let receivedTask = Task<Data?, Never> {
            var iterator = manager.incomingData.makeAsyncIterator()
            return await iterator.next()
        }
        await transport.simulateIncomingData(expectedFrame)
        let forwarded = await receivedTask.value
        #expect(forwarded == expectedFrame)

        // Simulate unexpected RFCOMM channel drop; auto-reconnect should fire.
        await transport.simulateUnexpectedDisconnect(reason: "Link supervision timeout")
        try await Task.sleep(for: .milliseconds(90))

        #expect(await transport.connectCallCount >= 2)
        #expect(await manager.snapshotState().connectionState.isConnected)

        // Manual disconnect must suppress further auto-reconnect.
        await manager.disconnect()
        let countAfterManualDisconnect = await transport.connectCallCount
        try await Task.sleep(for: .milliseconds(60))
        #expect(await transport.connectCallCount == countAfterManualDisconnect)
        #expect(await !manager.snapshotState().connectionState.isConnected)

        await manager.stop()
    }

    @Test("DeviceDiscovery deduplicates duplicate paired entries and BluetoothManager preserves connecting state during refresh")
    func discoveryDedupAndRefreshPreservesConnectingState() async throws {
        let disconnectedPrimary = DiscoveredBluetoothDevice(
            name: "Buds3 Pro",
            address: "AA:BB:CC:DD:EE:FF",
            model: .galaxyBuds3Pro,
            isConnected: false
        )
        let connectedPrimaryDuplicate = DiscoveredBluetoothDevice(
            name: "Dulan's Buds3 Pro",
            address: "aa:bb:cc:dd:ee:ff",
            model: .galaxyBuds3Pro,
            isConnected: true
        )
        let secondaryPair = DiscoveredBluetoothDevice(
            name: "Work Buds3 Pro",
            address: "11:22:33:44:55:66",
            model: .galaxyBuds3Pro,
            isConnected: false
        )
        let discovery = MockDeviceDiscovery(
            status: .authorized,
            devices: [secondaryPair, disconnectedPrimary, connectedPrimaryDuplicate]
        )

        let filtered = await discovery.pairedBuds3ProDevices()
        #expect(filtered.count == 2)
        #expect(filtered.first?.id == "aa:bb:cc:dd:ee:ff")
        #expect(filtered.first?.isConnected == true)

        let transport = MockBluetoothTransport()
        await transport.setConnectDelay(.milliseconds(120))
        let manager = BluetoothManager(
            discovery: discovery,
            transport: transport,
            logger: DiagnosticsLogger(),
            connectionPolicy: ConnectionPolicy(attemptTimeout: .milliseconds(500), maxRetryAttempts: 0, retryBaseDelay: .milliseconds(10))
        )

        let connectTask = Task {
            try await manager.connect(to: connectedPrimaryDuplicate)
        }
        try await Task.sleep(for: .milliseconds(25))

        // Refreshing paired devices while connecting must NOT clobber `.connecting` back to `.disconnected`.
        _ = await manager.refreshPairedDevices()
        let midConnectState = await manager.snapshotState().connectionState
        if case .connecting = midConnectState {
            // Expected
        } else {
            Issue.record("Expected .connecting state to be preserved during refresh, got \(midConnectState)")
        }

        try await connectTask.value
        #expect(await manager.snapshotState().connectionState.isConnected)
        await manager.stop()
    }
}
