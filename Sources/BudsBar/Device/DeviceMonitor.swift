import Foundation

/// Actor coordinating live Samsung SPP telemetry monitoring over `BluetoothManager`.
/// Parses incoming RFCOMM bytes via `SPPMessageParser`, dispatches request/response
/// queries through `SerialCommandQueue`, and publishes immutable `DeviceState` snapshots.
public actor DeviceMonitor {
    private let bluetoothManager: BluetoothManager
    private let logger: DiagnosticsLogger
    private let capabilities: Buds3ProCapabilities
    private let firmwareService: FirmwareInfoService
    private let commandQueue: SerialCommandQueue

    private var parser = SPPMessageParser()
    private var currentState: DeviceState = .initial
    private var currentFirmwareInfo: FirmwareInfo = .unknown
    private var stateContinuation: AsyncStream<DeviceState>.Continuation?
    private var bluetoothStateTask: Task<Void, Never>?
    private var incomingDataTask: Task<Void, Never>?
    private var wasConnected: Bool = false

    public nonisolated let stateUpdates: AsyncStream<DeviceState>

    public init(
        bluetoothManager: BluetoothManager,
        logger: DiagnosticsLogger = DiagnosticsLogger(),
        capabilities: Buds3ProCapabilities = .buds3ProDefault,
        commandTimeout: Duration = .seconds(3)
    ) {
        self.bluetoothManager = bluetoothManager
        self.logger = logger
        self.capabilities = capabilities
        self.firmwareService = FirmwareInfoService(capabilities: capabilities)
        self.commandQueue = SerialCommandQueue(
            capabilities: capabilities,
            defaultTimeout: commandTimeout
        ) { rawBytes in
            try await bluetoothManager.sendRaw(rawBytes)
        }

        var capturedContinuation: AsyncStream<DeviceState>.Continuation?
        self.stateUpdates = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.stateContinuation = capturedContinuation
    }

    public func start() {
        guard bluetoothStateTask == nil, incomingDataTask == nil else { return }

        let btStates = bluetoothManager.stateUpdates
        let rawBytes = bluetoothManager.incomingData

        bluetoothStateTask = Task { [weak self] in
            await self?.bluetoothManager.start()
            for await btState in btStates {
                guard let self else { break }
                await self.handleBluetoothStateChange(btState)
            }
        }

        incomingDataTask = Task { [weak self] in
            for await chunk in rawBytes {
                guard let self else { break }
                await self.handleIncomingChunk(chunk)
            }
        }
    }

    public func stop() async {
        bluetoothStateTask?.cancel()
        bluetoothStateTask = nil
        incomingDataTask?.cancel()
        incomingDataTask = nil
        await commandQueue.cancelAll()
        parser.reset()
        wasConnected = false
        currentFirmwareInfo = .unknown
        publishState(.initial)
    }

    public func snapshotState() -> DeviceState {
        currentState
    }

    public func snapshotFirmwareInfo() -> FirmwareInfo {
        currentFirmwareInfo
    }

    /// Requests read-only firmware build information (`DEBUG_BUILD_INFO`, MsgID 40).
    public func requestFirmwareVersion() async {
        guard currentState.connectionState.isConnected else { return }
        let query = SPPMessage(messageId: SamsungMessageID.debugBuildInfo.rawValue)
        do {
            if let response = try await commandQueue.enqueue(
                query,
                expectingResponseId: SamsungMessageID.debugBuildInfo.rawValue
            ) {
                applyFirmwarePayload(response.payload)
            }
        } catch {
            await logger.log(.warning, category: "Device", "Firmware version query did not complete: \(error)")
        }
    }

    private func handleBluetoothStateChange(_ btState: DeviceState) async {
        let nowConnected = btState.connectionState.isConnected

        if !nowConnected {
            if wasConnected {
                await commandQueue.cancelAll()
                parser.reset()
            }
            wasConnected = false
            currentFirmwareInfo = .unknown
            publishState(
                DeviceState(
                    model: btState.model,
                    deviceName: btState.deviceName,
                    connectionState: btState.connectionState,
                    battery: .unknown,
                    leftPlacement: .unknown,
                    rightPlacement: .unknown,
                    firmwareVersion: .unknown
                )
            )
            return
        }

        let merged = DeviceState(
            model: btState.model,
            deviceName: btState.deviceName,
            connectionState: btState.connectionState,
            battery: currentState.battery,
            leftPlacement: currentState.leftPlacement,
            rightPlacement: currentState.rightPlacement,
            firmwareVersion: currentState.firmwareVersion
        )
        publishState(merged)

        if !wasConnected {
            wasConnected = true
            Task { [weak self] in
                await self?.requestFirmwareVersion()
            }
        }
    }

    private func handleIncomingChunk(_ chunk: Data) async {
        let parsed = parser.append(chunk)

        for error in parsed.errors {
            await logger.log(.warning, category: "Protocol", "SPP parse error: \(error)")
        }

        for message in parsed.messages {
            await commandQueue.handleIncoming(message)
            await handleParsedMessage(message)
        }
    }

    private func handleParsedMessage(_ message: SPPMessage) async {
        guard let msgId = SamsungMessageID(rawValue: message.messageId) else {
            return
        }

        switch msgId {
        case .statusUpdated:
            if let decoded = DeviceTelemetryDecoder.decodeStatusUpdated(message.payload) {
                applyStatusTelemetry(decoded)
            } else {
                await logger.log(.warning, category: "Device", "Ignored malformed STATUS_UPDATED payload (\(message.payload.count)B)")
            }

        case .extendedStatusUpdated:
            if let decoded = DeviceTelemetryDecoder.decodeExtendedStatusUpdated(message.payload) {
                applyStatusTelemetry(decoded)
            } else {
                await logger.log(.warning, category: "Device", "Ignored malformed EXTENDED_STATUS_UPDATED payload (\(message.payload.count)B)")
            }

        case .debugBuildInfo, .versionInfo:
            applyFirmwarePayload(message.payload)

        default:
            break
        }
    }

    private func applyStatusTelemetry(_ decoded: DecodedStatusTelemetry) {
        let updated = DeviceState(
            model: currentState.model,
            deviceName: currentState.deviceName,
            connectionState: currentState.connectionState,
            battery: decoded.battery,
            leftPlacement: decoded.leftPlacement,
            rightPlacement: decoded.rightPlacement,
            firmwareVersion: currentState.firmwareVersion
        )
        publishState(updated)
    }

    private func applyFirmwarePayload(_ payload: Data) {
        let decodedVersion = DeviceTelemetryDecoder.decodeFirmwareVersion(payload)
        currentFirmwareInfo = firmwareService.evaluate(installedVersion: decodedVersion)
        let updated = DeviceState(
            model: currentState.model,
            deviceName: currentState.deviceName,
            connectionState: currentState.connectionState,
            battery: currentState.battery,
            leftPlacement: currentState.leftPlacement,
            rightPlacement: currentState.rightPlacement,
            firmwareVersion: decodedVersion
        )
        publishState(updated)
    }

    private func publishState(_ newState: DeviceState) {
        currentState = newState
        stateContinuation?.yield(newState)
    }
}
