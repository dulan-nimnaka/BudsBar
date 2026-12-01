import Foundation

/// Actor coordinating live Samsung SPP telemetry monitoring and validated control commands
/// over `BluetoothManager`.
/// Parses incoming RFCOMM bytes via `SPPMessageParser`, dispatches commands through
/// `SerialCommandQueue`, and publishes immutable `DeviceState` snapshots.
public actor DeviceMonitor {
    private let bluetoothManager: BluetoothManager
    private let logger: DiagnosticsLogger
    private let capabilities: Buds3ProCapabilities
    private let firmwareService: FirmwareInfoService
    private let commandQueue: SerialCommandQueue

    private var parser = SPPMessageParser()
    private var currentState: DeviceState = .initial
    private var currentFirmwareInfo: FirmwareInfo = .unknown
    private var securityMetrics: ProtocolSecurityMetrics = .zero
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
        if currentState.findMy.isRinging, currentState.connectionState.isConnected {
            try? await stopFindMyEarbuds()
        }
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

    public func snapshotSecurityMetrics() -> ProtocolSecurityMetrics {
        securityMetrics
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

    // MARK: - Noise Cancellation & Listening Controls (Phase 5)

    public func setNoiseControlMode(_ mode: NoiseControlMode) async throws {
        try await sendControlCommand(NoiseControlCommands.setMode(mode))
        updateNoiseControl(currentState.noiseControl.updating(mode: .known(mode)))
    }

    public func setAncLevel(_ level: Int) async throws {
        let clamped = NoiseControlCommands.clamp(level, to: NoiseControlSettings.ancLevelRange)
        try await sendControlCommand(NoiseControlCommands.setAncLevel(clamped))
        updateNoiseControl(currentState.noiseControl.updating(ancLevel: .known(clamped)))
    }

    public func setAmbientVolume(_ level: Int) async throws {
        let clamped = NoiseControlCommands.clamp(level, to: NoiseControlSettings.ambientVolumeRange)
        try await sendControlCommand(NoiseControlCommands.setAmbientVolume(clamped))
        updateNoiseControl(currentState.noiseControl.updating(ambientVolume: .known(clamped)))
    }

    public func setExtraHighAmbient(_ enabled: Bool) async throws {
        try await sendControlCommand(NoiseControlCommands.setExtraHighAmbient(enabled))
        updateNoiseControl(currentState.noiseControl.updating(extraHighAmbient: .known(enabled)))
    }

    public func setCustomizeAmbient(
        enabled: Bool,
        left: Int,
        right: Int,
        tone: AmbientSoundTone
    ) async throws {
        let clampedLeft = NoiseControlCommands.clamp(left, to: NoiseControlSettings.ambientVolumeRange)
        let clampedRight = NoiseControlCommands.clamp(right, to: NoiseControlSettings.ambientVolumeRange)
        try await sendControlCommand(
            NoiseControlCommands.setCustomizeAmbient(
                enabled: enabled,
                left: clampedLeft,
                right: clampedRight,
                tone: tone
            )
        )
        updateNoiseControl(
            currentState.noiseControl.updating(
                ambientCustomEnabled: .known(enabled),
                ambientCustomLeft: .known(clampedLeft),
                ambientCustomRight: .known(clampedRight),
                ambientCustomTone: .known(tone)
            )
        )
    }

    public func setDetectConversations(_ enabled: Bool) async throws {
        try await sendControlCommand(NoiseControlCommands.setDetectConversations(enabled))
        updateNoiseControl(currentState.noiseControl.updating(detectConversations: .known(enabled)))
    }

    public func setDetectConversationsDuration(_ duration: ConversationDetectDuration) async throws {
        try await sendControlCommand(NoiseControlCommands.setDetectConversationsDuration(duration))
        updateNoiseControl(currentState.noiseControl.updating(detectConversationsDuration: .known(duration)))
    }

    public func setNoiseControlsWithOneEarbud(_ enabled: Bool) async throws {
        try await sendControlCommand(NoiseControlCommands.setNoiseControlsWithOneEarbud(enabled))
        updateNoiseControl(currentState.noiseControl.updating(noiseControlsWithOneEarbud: .known(enabled)))
    }

    public func setSidetone(_ enabled: Bool) async throws {
        try await sendControlCommand(NoiseControlCommands.setSidetone(enabled))
        updateNoiseControl(currentState.noiseControl.updating(sidetone: .known(enabled)))
    }

    public func setAmbientDuringCalls(_ enabled: Bool) async throws {
        try await sendControlCommand(NoiseControlCommands.setAmbientDuringCalls(enabled))
        updateNoiseControl(currentState.noiseControl.updating(ambientDuringCalls: .known(enabled)))
    }

    // MARK: - Equalizer (Samsung Earbud DSP — Phase 6)

    public func requestCustomEqualizerData() async throws {
        guard currentState.connectionState.isConnected else {
            throw TransportError.notConnected
        }
        if let response = try await commandQueue.enqueue(
            EqualizerCommands.requestCustomEqualizerData(),
            expectingResponseId: SamsungMessageID.customEqualizeRecv.rawValue
        ) {
            applyCustomEqualizerPayload(response.payload)
        }
    }

    public func setEqualizerPreset(
        _ preset: EqualizerPreset,
        useOneBasedWireIndex: Bool = false
    ) async throws {
        try await sendControlCommand(
            EqualizerCommands.setPreset(preset, useOneBasedWireIndex: useOneBasedWireIndex)
        )
        updateEqualizer(
            currentState.equalizer.updating(
                activePreset: .known(preset),
                lastDSPCommandAcknowledged: false
            )
        )
    }

    public func applyCustomEqualizer(
        bands: [Int],
        useOneBasedWireIndex: Bool = false
    ) async throws {
        let normalized = CustomEqualizerProfile.normalizedBands(bands)
        try await sendControlCommand(EqualizerCommands.setCustomBands(normalized))
        try await sendControlCommand(
            EqualizerCommands.setPreset(.custom, useOneBasedWireIndex: useOneBasedWireIndex)
        )
        updateEqualizer(
            currentState.equalizer.updating(
                activePreset: .known(.custom),
                customBands: .known(normalized),
                lastDSPCommandAcknowledged: false
            )
        )
    }

    public func resetEqualizerToDefaults(useOneBasedWireIndex: Bool = false) async throws {
        try await setEqualizerPreset(.normal, useOneBasedWireIndex: useOneBasedWireIndex)
    }

    // MARK: - Earbud Touch Customisation (Read-Before-Write — Phase 7)

    public func setTouchpadLock(_ locked: Bool) async throws {
        guard currentState.connectionState.isConnected else {
            throw TransportError.notConnected
        }
        guard currentState.touchControls.hasReadExistingSettings else {
            throw EarbudControlError.existingSettingsNotRead
        }
        if currentState.touchControls.touchpadLocked == .known(locked) {
            return
        }
        try await sendControlCommand(EarbudControlCommands.setTouchpadLock(locked))
        updateTouchControls(currentState.touchControls.updating(touchpadLocked: .known(locked)))
    }

    /// Updates left earbud touch-and-hold while preserving the existing right earbud setting (`REQ-007`).
    public func setLeftTouchHoldAction(_ action: TouchHoldAction) async throws {
        guard currentState.connectionState.isConnected else {
            throw TransportError.notConnected
        }
        guard currentState.touchControls.hasReadExistingSettings,
              let currentRight = currentState.touchControls.rightTouchHold.value else {
            throw EarbudControlError.existingSettingsNotRead
        }
        if currentState.touchControls.leftTouchHold == .known(action) {
            return
        }
        try await sendControlCommand(
            EarbudControlCommands.setTouchHoldActions(left: action, right: currentRight)
        )
        updateTouchControls(currentState.touchControls.updating(leftTouchHold: .known(action)))
    }

    /// Updates right earbud touch-and-hold while preserving the existing left earbud setting (`REQ-007`).
    public func setRightTouchHoldAction(_ action: TouchHoldAction) async throws {
        guard currentState.connectionState.isConnected else {
            throw TransportError.notConnected
        }
        guard currentState.touchControls.hasReadExistingSettings,
              let currentLeft = currentState.touchControls.leftTouchHold.value else {
            throw EarbudControlError.existingSettingsNotRead
        }
        if currentState.touchControls.rightTouchHold == .known(action) {
            return
        }
        try await sendControlCommand(
            EarbudControlCommands.setTouchHoldActions(left: currentLeft, right: action)
        )
        updateTouchControls(currentState.touchControls.updating(rightTouchHold: .known(action)))
    }

    public func setNoiseControlCycle(
        left: NoiseControlCycleMask,
        right: NoiseControlCycleMask
    ) async throws {
        guard currentState.connectionState.isConnected else {
            throw TransportError.notConnected
        }
        guard currentState.touchControls.hasReadExistingSettings else {
            throw EarbudControlError.existingSettingsNotRead
        }
        if currentState.touchControls.leftNoiseCycle == .known(left),
           currentState.touchControls.rightNoiseCycle == .known(right) {
            return
        }
        try await sendControlCommand(
            EarbudControlCommands.setNoiseControlCycle(left: left, right: right)
        )
        updateTouchControls(
            currentState.touchControls.updating(
                leftNoiseCycle: .known(left),
                rightNoiseCycle: .known(right)
            )
        )
    }

    /// Restores a previously saved touch control backup profile, writing only fields that differ.
    public func restoreSavedTouchProfile(_ profile: SavedTouchControlProfile) async throws {
        guard currentState.connectionState.isConnected else {
            throw TransportError.notConnected
        }
        guard currentState.touchControls.hasReadExistingSettings else {
            throw EarbudControlError.existingSettingsNotRead
        }
        try await setTouchpadLock(profile.touchpadLocked)
        if currentState.touchControls.leftTouchHold != .known(profile.leftTouchHold)
            || currentState.touchControls.rightTouchHold != .known(profile.rightTouchHold) {
            try await sendControlCommand(
                EarbudControlCommands.setTouchHoldActions(
                    left: profile.leftTouchHold,
                    right: profile.rightTouchHold
                )
            )
            updateTouchControls(
                currentState.touchControls.updating(
                    leftTouchHold: .known(profile.leftTouchHold),
                    rightTouchHold: .known(profile.rightTouchHold)
                )
            )
        }
        try await setNoiseControlCycle(left: profile.leftNoiseCycle, right: profile.rightNoiseCycle)
    }

    // MARK: - Find My Earbuds (Phase 7)

    public func startFindMyEarbuds(target: FindMyTarget) async throws {
        try await sendControlCommand(EarbudControlCommands.startFindMyEarbuds())
        switch target {
        case .left:
            try await sendControlCommand(EarbudControlCommands.muteEarbuds(leftMuted: false, rightMuted: true))
        case .right:
            try await sendControlCommand(EarbudControlCommands.muteEarbuds(leftMuted: true, rightMuted: false))
        case .both:
            try await sendControlCommand(EarbudControlCommands.muteEarbuds(leftMuted: false, rightMuted: false))
        }
        updateFindMy(FindMyState(isRinging: true, activeTarget: target))
    }

    public func stopFindMyEarbuds() async throws {
        try await sendControlCommand(EarbudControlCommands.stopFindMyEarbuds())
        updateFindMy(.idle)
    }

    private func sendControlCommand(_ message: SPPMessage) async throws {
        guard currentState.connectionState.isConnected else {
            throw TransportError.notConnected
        }
        do {
            _ = try await commandQueue.enqueue(message)
        } catch let error as SPPProtocolError {
            switch error {
            case .fotaCommandBlocked, .unsupportedOutgoingMessageId, .payloadTooLarge:
                securityMetrics.blockedOutgoingCommands += 1
            default:
                break
            }
            throw error
        }
    }

    // MARK: - Transport & Protocol Handling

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
                    firmwareVersion: .unknown,
                    noiseControl: .unknown,
                    equalizer: .unknown,
                    touchControls: .unknown,
                    findMy: .idle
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
            firmwareVersion: currentState.firmwareVersion,
            noiseControl: currentState.noiseControl,
            equalizer: currentState.equalizer,
            touchControls: currentState.touchControls,
            findMy: currentState.findMy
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
            switch error {
            case .crcMismatch:
                securityMetrics.crcErrors += 1
            case .invalidHeaderSize, .invalidEOM:
                securityMetrics.framingErrors += 1
            case .bufferOverflow:
                securityMetrics.bufferOverflows += 1
            default:
                break
            }
            await logger.log(.warning, category: "Protocol", "SPP parse error: \(error)")
        }

        for message in parsed.messages {
            securityMetrics.framesReceived += 1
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
                securityMetrics.malformedPayloads += 1
                await logger.log(.warning, category: "Device", "Ignored malformed STATUS_UPDATED payload (\(message.payload.count)B)")
            }

        case .extendedStatusUpdated:
            if let decoded = DeviceTelemetryDecoder.decodeExtendedStatusUpdated(message.payload) {
                applyStatusTelemetry(decoded)
            } else {
                securityMetrics.malformedPayloads += 1
                await logger.log(.warning, category: "Device", "Ignored malformed EXTENDED_STATUS_UPDATED payload (\(message.payload.count)B)")
            }

        case .noiseControlsUpdate:
            if let mode = DeviceTelemetryDecoder.decodeNoiseControlsUpdate(message.payload) {
                updateNoiseControl(currentState.noiseControl.updating(mode: .known(mode)))
            } else {
                securityMetrics.malformedPayloads += 1
                await logger.log(.warning, category: "Device", "Ignored malformed NOISE_CONTROLS_UPDATE payload (\(message.payload.count)B)")
            }

        case .customEqualizeRecv:
            applyCustomEqualizerPayload(message.payload)

        case .resp:
            if currentState.equalizer.activePreset != .unknown {
                updateEqualizer(currentState.equalizer.updating(lastDSPCommandAcknowledged: true))
            }

        case .debugBuildInfo, .versionInfo:
            applyFirmwarePayload(message.payload)

        default:
            break
        }
    }

    private func applyStatusTelemetry(_ decoded: DecodedStatusTelemetry) {
        let nextEqualizer: EqualizerState
        if let preset = decoded.equalizerPreset {
            nextEqualizer = currentState.equalizer.updating(
                activePreset: preset,
                lastDSPCommandAcknowledged: preset != .unknown
            )
        } else {
            nextEqualizer = currentState.equalizer
        }

        let updated = DeviceState(
            model: currentState.model,
            deviceName: currentState.deviceName,
            connectionState: currentState.connectionState,
            battery: decoded.battery,
            leftPlacement: decoded.leftPlacement,
            rightPlacement: decoded.rightPlacement,
            firmwareVersion: currentState.firmwareVersion,
            noiseControl: decoded.noiseControl ?? currentState.noiseControl,
            equalizer: nextEqualizer,
            touchControls: decoded.touchControls ?? currentState.touchControls,
            findMy: currentState.findMy
        )
        publishState(updated)
    }

    private func applyCustomEqualizerPayload(_ payload: Data) {
        guard let decoded = DeviceTelemetryDecoder.decodeCustomEqualizerData(payload) else {
            securityMetrics.malformedPayloads += 1
            Task { [logger] in
                await logger.log(.warning, category: "Device", "Ignored malformed CUSTOM_EQUALIZE_RECV payload (\(payload.count)B)")
            }
            return
        }
        updateEqualizer(
            currentState.equalizer.updating(
                customBands: .known(decoded.customBands),
                presetCurves: decoded.presetCurves,
                lastDSPCommandAcknowledged: true
            )
        )
    }

    private func applyFirmwarePayload(_ payload: Data) {
        let decodedVersion = DeviceTelemetryDecoder.decodeFirmwareVersion(payload)
        currentFirmwareInfo = firmwareService.evaluate(installedVersion: decodedVersion)
        publishState(
            DeviceState(
                model: currentState.model,
                deviceName: currentState.deviceName,
                connectionState: currentState.connectionState,
                battery: currentState.battery,
                leftPlacement: currentState.leftPlacement,
                rightPlacement: currentState.rightPlacement,
                firmwareVersion: decodedVersion,
                noiseControl: currentState.noiseControl,
                equalizer: currentState.equalizer,
                touchControls: currentState.touchControls,
                findMy: currentState.findMy
            )
        )
    }

    private func updateNoiseControl(_ noiseControl: NoiseControlSettings) {
        publishState(
            DeviceState(
                model: currentState.model,
                deviceName: currentState.deviceName,
                connectionState: currentState.connectionState,
                battery: currentState.battery,
                leftPlacement: currentState.leftPlacement,
                rightPlacement: currentState.rightPlacement,
                firmwareVersion: currentState.firmwareVersion,
                noiseControl: noiseControl,
                equalizer: currentState.equalizer,
                touchControls: currentState.touchControls,
                findMy: currentState.findMy
            )
        )
    }

    private func updateEqualizer(_ equalizer: EqualizerState) {
        publishState(
            DeviceState(
                model: currentState.model,
                deviceName: currentState.deviceName,
                connectionState: currentState.connectionState,
                battery: currentState.battery,
                leftPlacement: currentState.leftPlacement,
                rightPlacement: currentState.rightPlacement,
                firmwareVersion: currentState.firmwareVersion,
                noiseControl: currentState.noiseControl,
                equalizer: equalizer,
                touchControls: currentState.touchControls,
                findMy: currentState.findMy
            )
        )
    }

    private func updateTouchControls(_ touchControls: TouchControlSettings) {
        publishState(
            DeviceState(
                model: currentState.model,
                deviceName: currentState.deviceName,
                connectionState: currentState.connectionState,
                battery: currentState.battery,
                leftPlacement: currentState.leftPlacement,
                rightPlacement: currentState.rightPlacement,
                firmwareVersion: currentState.firmwareVersion,
                noiseControl: currentState.noiseControl,
                equalizer: currentState.equalizer,
                touchControls: touchControls,
                findMy: currentState.findMy
            )
        )
    }

    private func updateFindMy(_ findMy: FindMyState) {
        publishState(
            DeviceState(
                model: currentState.model,
                deviceName: currentState.deviceName,
                connectionState: currentState.connectionState,
                battery: currentState.battery,
                leftPlacement: currentState.leftPlacement,
                rightPlacement: currentState.rightPlacement,
                firmwareVersion: currentState.firmwareVersion,
                noiseControl: currentState.noiseControl,
                equalizer: currentState.equalizer,
                touchControls: currentState.touchControls,
                findMy: findMy
            )
        )
    }

    private func publishState(_ newState: DeviceState) {
        currentState = newState
        stateContinuation?.yield(newState)
    }
}
