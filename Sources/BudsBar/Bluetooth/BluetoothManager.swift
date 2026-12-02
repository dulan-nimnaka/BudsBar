import Foundation

/// High-level actor coordinating Bluetooth device discovery, RFCOMM connection lifecycle,
/// bounded auto-reconnect on unexpected drop, and immutable `DeviceState` publication.
public actor BluetoothManager {
    private let discovery: any DeviceDiscoveryProtocol
    private let connection: BluetoothConnection
    private let logger: DiagnosticsLogger
    private var autoReconnectPolicy: ConnectionPolicy

    private var stateContinuation: AsyncStream<DeviceState>.Continuation?
    private var incomingDataContinuation: AsyncStream<Data>.Continuation?

    public nonisolated let stateUpdates: AsyncStream<DeviceState>
    public nonisolated let incomingData: AsyncStream<Data>

    private var currentState: DeviceState = .initial
    private var pairedBuds: [DiscoveredBluetoothDevice] = []
    private var lastTargetDevice: DiscoveredBluetoothDevice?
    private var userInitiatedDisconnect: Bool = false
    private var eventLoopTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?

    public init(
        discovery: any DeviceDiscoveryProtocol = IOBluetoothDeviceDiscovery(),
        transport: any RFCOMMTransportProtocol = IOBluetoothRFCOMMTransport(),
        logger: DiagnosticsLogger = DiagnosticsLogger(),
        connectionPolicy: ConnectionPolicy = .production
    ) {
        self.discovery = discovery
        self.connection = BluetoothConnection(transport: transport, logger: logger, policy: connectionPolicy)
        self.logger = logger
        self.autoReconnectPolicy = connectionPolicy

        var capturedStateCont: AsyncStream<DeviceState>.Continuation?
        self.stateUpdates = AsyncStream { continuation in
            capturedStateCont = continuation
        }
        self.stateContinuation = capturedStateCont

        var capturedDataCont: AsyncStream<Data>.Continuation?
        self.incomingData = AsyncStream { continuation in
            capturedDataCont = continuation
        }
        self.incomingDataContinuation = capturedDataCont
    }

    public func updateConnectionPolicy(_ newPolicy: ConnectionPolicy) async {
        autoReconnectPolicy = newPolicy
        await connection.updatePolicy(newPolicy)
    }

    /// Starts observing transport events. Safe to call once at startup.
    public func start() {
        guard eventLoopTask == nil else { return }
        let stream = connection.events
        eventLoopTask = Task { [weak self] in
            for await event in stream {
                guard let self else { break }
                await self.handleTransportEvent(event)
            }
        }
    }

    public func stop() async {
        userInitiatedDisconnect = true
        reconnectTask?.cancel()
        reconnectTask = nil
        eventLoopTask?.cancel()
        eventLoopTask = nil
        await connection.disconnect()
        updateState(.initial)
    }

    public func permissionStatus() -> BluetoothPermissionStatus {
        discovery.permissionStatus()
    }

    public func snapshotState() -> DeviceState {
        currentState
    }

    public func discoveredDevices() -> [DiscoveredBluetoothDevice] {
        pairedBuds
    }

    /// Refreshes paired Samsung Galaxy Buds3 Pro (SM-R630) devices without active BLE scanning.
    @discardableResult
    public func refreshPairedDevices() async -> [DiscoveredBluetoothDevice] {
        let status = discovery.permissionStatus()
        if status == .denied || status == .restricted {
            await logger.log(.warning, category: "Bluetooth", "Bluetooth permission status: \(status.displayLabel)")
            updateState(
                DeviceState(
                    model: currentState.model,
                    deviceName: currentState.deviceName,
                    connectionState: .failed(reason: status.displayLabel)
                )
            )
            return []
        }

        let previousState = currentState.connectionState
        if previousState == .disconnected {
            updateConnectionState(.discovering)
        }

        let devices = await discovery.pairedBuds3ProDevices()
        pairedBuds = devices
        await logger.log(.info, category: "Bluetooth", "Found \(devices.count) paired Galaxy Buds3 Pro device(s)")

        if previousState == .disconnected {
            updateConnectionState(.disconnected)
        }
        return devices
    }

    /// Connects to a specific discovered Galaxy Buds3 Pro device.
    public func connect(to device: DiscoveredBluetoothDevice) async throws {
        let status = discovery.permissionStatus()
        guard status != .denied && status != .restricted else {
            let failure = ConnectionState.failed(reason: status.displayLabel)
            updateConnectionState(failure)
            throw TransportError.permissionDenied
        }

        start()
        reconnectTask?.cancel()
        reconnectTask = nil
        userInitiatedDisconnect = false
        lastTargetDevice = device

        updateState(
            DeviceState(
                model: device.model,
                deviceName: .known(device.name),
                connectionState: .connecting(deviceName: device.name)
            )
        )

        do {
            try await connection.connect(
                deviceAddress: device.address,
                serviceUUIDs: BudsModel.sppServiceUUIDCandidates
            ) { [weak self] intermediateState in
                await self?.updateConnectionState(intermediateState)
            }

            updateState(
                DeviceState(
                    model: device.model,
                    deviceName: .known(device.name),
                    connectionState: .connected(deviceName: device.name)
                )
            )
        } catch {
            updateState(
                DeviceState(
                    model: device.model,
                    deviceName: .known(device.name),
                    connectionState: .failed(reason: "\(error)")
                )
            )
            throw error
        }
    }

    /// Disconnects cleanly and suppresses automatic reconnection until the user connects again.
    public func disconnect() async {
        userInitiatedDisconnect = true
        reconnectTask?.cancel()
        reconnectTask = nil
        await connection.disconnect()
        updateState(
            DeviceState(
                model: currentState.model,
                deviceName: currentState.deviceName,
                connectionState: .disconnected
            )
        )
    }

    public func sendRaw(_ data: Data) async throws {
        try await connection.send(data)
    }

    private func handleTransportEvent(_ event: TransportEvent) async {
        switch event {
        case .stateChanged(let newState):
            if newState.isConnected {
                await connection.markConnected()
            }
            updateConnectionState(newState)
        case .receivedData(let data):
            incomingDataContinuation?.yield(data)
        case .disconnected(let reason):
            await connection.markDisconnected()
            if let reason {
                await logger.log(.warning, category: "Bluetooth", "Unexpected disconnect: \(reason)")
            }
            updateState(
                DeviceState(
                    model: currentState.model,
                    deviceName: currentState.deviceName,
                    connectionState: .disconnected
                )
            )
            if !userInitiatedDisconnect, let target = lastTargetDevice, autoReconnectPolicy.maxRetryAttempts > 0 {
                scheduleAutoReconnect(for: target)
            }
        }
    }

    private func scheduleAutoReconnect(for device: DiscoveredBluetoothDevice) {
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: self.autoReconnectPolicy.retryBaseDelay)
                try Task.checkCancellation()
                try await self.connect(to: device)
            } catch {
                await self.logger.log(.warning, category: "Bluetooth", "Auto-reconnect did not recover: \(error)")
            }
        }
    }

    private func updateConnectionState(_ newConnectionState: ConnectionState) {
        updateState(
            DeviceState(
                model: currentState.model,
                deviceName: currentState.deviceName,
                connectionState: newConnectionState,
                battery: newConnectionState.isConnected ? currentState.battery : .unknown,
                leftPlacement: newConnectionState.isConnected ? currentState.leftPlacement : .unknown,
                rightPlacement: newConnectionState.isConnected ? currentState.rightPlacement : .unknown,
                firmwareVersion: newConnectionState.isConnected ? currentState.firmwareVersion : .unknown
            )
        )
    }

    private func updateState(_ newState: DeviceState) {
        currentState = newState
        stateContinuation?.yield(newState)
    }
}
