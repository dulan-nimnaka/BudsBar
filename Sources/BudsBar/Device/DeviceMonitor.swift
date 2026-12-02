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
    private var negotiatedFramingMode: SPPFramingMode = .standard
    private var sentManagerHandshake: Bool = false
    private var hasQueriedFirmwareCandidates: Bool = false
    private var awaitingEqualizerAck: Bool = false
    private var lastLoggedExtendedStatusSummary: String?
    private var firmwareQueryFallbackTask: Task<Void, Never>?
    private var stateContinuation: AsyncStream<DeviceState>.Continuation?
    private var touchActionContinuation: AsyncStream<TouchHoldAction>.Continuation?
    private var bluetoothStateTask: Task<Void, Never>?
    private var incomingDataTask: Task<Void, Never>?
    private var wasConnected: Bool = false

    public nonisolated let stateUpdates: AsyncStream<DeviceState>
    public nonisolated let touchActionEvents: AsyncStream<TouchHoldAction>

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

        var capturedTouchContinuation: AsyncStream<TouchHoldAction>.Continuation?
        self.touchActionEvents = AsyncStream { continuation in
            capturedTouchContinuation = continuation
        }
        self.touchActionContinuation = capturedTouchContinuation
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
        firmwareQueryFallbackTask?.cancel()
        firmwareQueryFallbackTask = nil
        await commandQueue.cancelAll()
        parser.reset()
        wasConnected = false
        sentManagerHandshake = false
        hasQueriedFirmwareCandidates = false
        awaitingEqualizerAck = false
        lastLoggedExtendedStatusSummary = nil
        negotiatedFramingMode = .standard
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

    /// Sends the read-only Samsung client handshake (`MANAGER_INFO` 136), then queries firmware version
    /// (`VERSION_INFO` 99, `DEBUG_GET_VERSION` 36, `DEBUG_BUILD_INFO` 40) once `MANAGER_INFO` responds (or after a short fallback).
    public func requestFirmwareVersion() async {
        guard currentState.connectionState.isConnected else { return }
        if !sentManagerHandshake {
            sentManagerHandshake = true
            let handshake = SPPMessage(
                messageId: SamsungMessageID.managerInfo.rawValue,
                type: .request,
                payload: Data([0x01, 0x02, 0x00]),
                framingMode: negotiatedFramingMode
            )
            do {
                _ = try await commandQueue.enqueue(handshake)
                await logger.log(.debug, category: "Protocol", "TX SPP handshake id=\(SamsungMessageID.managerInfo.rawValue) mode=\(negotiatedFramingMode)")
            } catch {
                await logger.log(.debug, category: "Device", "Handshake id=136 failed to send: \(error)")
            }
            firmwareQueryFallbackTask?.cancel()
            firmwareQueryFallbackTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await self?.sendFirmwareQueriesIfNeeded()
            }
            return
        }
        await sendFirmwareQueriesIfNeeded()
    }

    private func sendFirmwareQueriesIfNeeded() async {
        guard currentState.connectionState.isConnected,
              currentState.firmwareVersion == .unknown,
              !hasQueriedFirmwareCandidates else {
            return
        }
        hasQueriedFirmwareCandidates = true
        let candidates: [SamsungMessageID] = [.versionInfo, .debugGetVersion, .debugBuildInfo]
        for candidate in candidates {
            guard currentState.connectionState.isConnected else { return }
            if currentState.firmwareVersion != .unknown { return }
            let query = SPPMessage(messageId: candidate.rawValue, framingMode: negotiatedFramingMode)
            do {
                _ = try await commandQueue.enqueue(query)
                await logger.log(.debug, category: "Protocol", "TX SPP query id=\(candidate.rawValue) mode=\(negotiatedFramingMode)")
            } catch {
                await logger.log(.debug, category: "Device", "Firmware query id=\(candidate.rawValue) failed to send: \(error)")
            }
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
        guard currentState.connectionState.isConnected else {
            throw TransportError.notConnected
        }
        let previousEqualizer = currentState.equalizer
        let previousAwaitingAck = awaitingEqualizerAck
        awaitingEqualizerAck = true
        updateEqualizer(
            previousEqualizer.updating(
                activePreset: .known(preset),
                lastDSPCommandAcknowledged: false
            )
        )
        do {
            try await sendControlCommand(
                EqualizerCommands.setPreset(preset, useOneBasedWireIndex: useOneBasedWireIndex)
            )
        } catch {
            awaitingEqualizerAck = previousAwaitingAck
            updateEqualizer(previousEqualizer)
            throw error
        }
    }

    public func applyCustomEqualizer(
        bands: [Int],
        useOneBasedWireIndex: Bool = false
    ) async throws {
        guard currentState.connectionState.isConnected else {
            throw TransportError.notConnected
        }
        let normalized = CustomEqualizerProfile.normalizedBands(bands)
        let previousEqualizer = currentState.equalizer
        let previousAwaitingAck = awaitingEqualizerAck
        awaitingEqualizerAck = true
        updateEqualizer(
            previousEqualizer.updating(
                activePreset: .known(.custom),
                customBands: .known(normalized),
                lastDSPCommandAcknowledged: false
            )
        )
        do {
            try await sendControlCommand(EqualizerCommands.setCustomBands(normalized))
            if currentState.equalizer.lastDSPCommandAcknowledged {
                updateEqualizer(currentState.equalizer.updating(lastDSPCommandAcknowledged: false))
            }
            awaitingEqualizerAck = true
            try await sendControlCommand(
                EqualizerCommands.setPreset(.custom, useOneBasedWireIndex: useOneBasedWireIndex)
            )
        } catch {
            awaitingEqualizerAck = previousAwaitingAck
            updateEqualizer(previousEqualizer)
            throw error
        }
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
              let currentRightRaw = currentState.touchControls.rightTouchHold.value?.rawValue
                ?? currentState.touchControls.rawRightTouchHoldNibble else {
            throw EarbudControlError.existingSettingsNotRead
        }
        if currentState.touchControls.leftTouchHold == .known(action) {
            return
        }
        try await sendControlCommand(
            EarbudControlCommands.setTouchHoldActionsRaw(left: action.rawValue, right: currentRightRaw)
        )
        updateTouchControls(
            currentState.touchControls.updating(
                leftTouchHold: .known(action),
                rawLeftTouchHoldNibble: .some(action.rawValue)
            )
        )
    }

    /// Updates right earbud touch-and-hold while preserving the existing left earbud setting (`REQ-007`).
    public func setRightTouchHoldAction(_ action: TouchHoldAction) async throws {
        guard currentState.connectionState.isConnected else {
            throw TransportError.notConnected
        }
        guard currentState.touchControls.hasReadExistingSettings,
              let currentLeftRaw = currentState.touchControls.leftTouchHold.value?.rawValue
                ?? currentState.touchControls.rawLeftTouchHoldNibble else {
            throw EarbudControlError.existingSettingsNotRead
        }
        if currentState.touchControls.rightTouchHold == .known(action) {
            return
        }
        try await sendControlCommand(
            EarbudControlCommands.setTouchHoldActionsRaw(left: currentLeftRaw, right: action.rawValue)
        )
        updateTouchControls(
            currentState.touchControls.updating(
                rightTouchHold: .known(action),
                rawRightTouchHoldNibble: .some(action.rawValue)
            )
        )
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
        let isWearingAny = currentState.leftPlacement == .wearing
            || currentState.rightPlacement == .wearing
        try await sendControlCommand(EarbudControlCommands.startFindMyEarbuds(ringWhileWearing: isWearingAny))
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
        let adapted = SPPMessage(
            messageId: message.messageId,
            type: message.type,
            payload: message.payload,
            isFragment: message.isFragment,
            framingMode: negotiatedFramingMode
        )
        do {
            _ = try await commandQueue.enqueue(adapted)
            let loggedCommandIds: Set<UInt8> = [
                SamsungMessageID.noiseControls.rawValue,
                SamsungMessageID.setTouchAndHoldNoiseControls.rawValue,
                SamsungMessageID.noiseReductionLevel.rawValue,
                SamsungMessageID.equalizer.rawValue,
                SamsungMessageID.lockTouchpad.rawValue,
                SamsungMessageID.setTouchpadOption.rawValue,
                SamsungMessageID.findMyEarbudsStart.rawValue,
                SamsungMessageID.findMyEarbudsStop.rawValue,
                SamsungMessageID.muteEarbud.rawValue,
                SamsungMessageID.findMyEarbudsOnWearingStart.rawValue
            ]
            if loggedCommandIds.contains(adapted.messageId),
               !adapted.payload.isEmpty,
               adapted.payload.count <= 8 {
                let hex = adapted.payload.map { String(format: "%02X", $0) }.joined(separator: " ")
                await logger.log(.debug, category: "Protocol", "TX SPP cmd id=\(adapted.messageId) mode=\(adapted.framingMode) bytes=\(adapted.payload.count) payload=\(hex)")
            } else {
                await logger.log(.debug, category: "Protocol", "TX SPP cmd id=\(adapted.messageId) mode=\(adapted.framingMode) bytes=\(adapted.payload.count)")
            }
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
            sentManagerHandshake = false
            hasQueriedFirmwareCandidates = false
            awaitingEqualizerAck = false
            lastLoggedExtendedStatusSummary = nil
            firmwareQueryFallbackTask?.cancel()
            firmwareQueryFallbackTask = nil
            negotiatedFramingMode = .standard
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
        if message.framingMode != negotiatedFramingMode {
            negotiatedFramingMode = message.framingMode
            hasQueriedFirmwareCandidates = false
            await logger.log(.info, category: "Protocol", "Negotiated SPP framing mode: \(message.framingMode)")
            if currentState.firmwareVersion == .unknown {
                Task { [weak self] in
                    await self?.requestFirmwareVersion()
                }
            }
        }

        let isDiagnosticHighlight = message.type == .response
            || message.messageId == SamsungMessageID.resp.rawValue
            || message.messageId == SamsungMessageID.noiseControlsUpdate.rawValue
            || message.messageId == SamsungMessageID.customEqualizeRecv.rawValue
            || message.messageId == SamsungMessageID.touchUpdated.rawValue
            || message.messageId == SamsungMessageID.findMyEarbudsStop.rawValue
        if securityMetrics.framesReceived <= 50 || isDiagnosticHighlight {
            await logger.log(
                .debug,
                category: "Protocol",
                "RX SPP frame id=\(message.messageId) mode=\(message.framingMode) type=\(message.type == .response ? "resp" : "req") bytes=\(message.payload.count)"
            )
        }

        // Some SM-R630 builds include an explicit `R630...` firmware string inside unsolicited info frames (e.g., id=33/71/242).
        if currentState.firmwareVersion == .unknown,
           (message.messageId == 33 || message.messageId == 71 || message.messageId == 242) {
            let scanned = DeviceTelemetryDecoder.decodeFirmwareVersion(message.payload, requireModelPrefix: true)
            if scanned != .unknown {
                applyFirmwarePayload(message.payload, sourceMessageId: message.messageId)
            }
        }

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
                if let summary = DeviceTelemetryDecoder.redactedTouchAndStatusSummary(message.payload),
                   summary != lastLoggedExtendedStatusSummary {
                    lastLoggedExtendedStatusSummary = summary
                    await logger.log(.debug, category: "Protocol", summary)
                }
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
                awaitingEqualizerAck = false
                updateEqualizer(currentState.equalizer.updating(lastDSPCommandAcknowledged: true))
            }

        case .ack:
            if message.type == .response {
                await handleUniversalAck(message.payload)
            }

        case .equalizer, .customEqualizeSend:
            if message.type == .response {
                awaitingEqualizerAck = false
                updateEqualizer(currentState.equalizer.updating(lastDSPCommandAcknowledged: true))
            }

        case .touchUpdated:
            let hex = message.payload.prefix(8).map { String(format: "%02X", $0) }.joined(separator: " ")
            await logger.log(.debug, category: "Protocol", "RX TOUCH_UPDATED (145) payload=\(hex)")

        case .otherOption:
            await logger.log(.info, category: "Device", "Earbud touch-and-hold OTHER_OPTION (147) triggered (\(message.payload.count)B)")
            touchActionContinuation?.yield(.spotify)

        case .findMyEarbudsStop:
            updateFindMy(.idle)

        case .debugGetVersion, .debugBuildInfo, .versionInfo:
            applyFirmwarePayload(message.payload, sourceMessageId: message.messageId)

        case .managerInfo:
            firmwareQueryFallbackTask?.cancel()
            firmwareQueryFallbackTask = nil
            if currentState.firmwareVersion == .unknown && !hasQueriedFirmwareCandidates {
                Task { [weak self] in
                    await self?.sendFirmwareQueriesIfNeeded()
                }
            }

        default:
            break
        }
    }

    private func applyStatusTelemetry(_ decoded: DecodedStatusTelemetry) {
        let nextEqualizer: EqualizerState
        if let preset = decoded.equalizerPreset {
            if preset != .unknown {
                awaitingEqualizerAck = false
            }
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
        awaitingEqualizerAck = false
        updateEqualizer(
            currentState.equalizer.updating(
                customBands: .known(decoded.customBands),
                presetCurves: decoded.presetCurves,
                lastDSPCommandAcknowledged: true
            )
        )
    }

    private func applyFirmwarePayload(_ payload: Data, sourceMessageId: UInt8? = nil) {
        let decodedVersion = DeviceTelemetryDecoder.decodeFirmwareVersion(payload)
        if decodedVersion == .unknown, let sourceMessageId {
            let hexPreview = payload.prefix(32).map { String(format: "%02X", $0) }.joined(separator: " ")
            Task { [logger] in
                await logger.log(.debug, category: "Device", "Firmware payload id=\(sourceMessageId) (\(payload.count)B) undecoded hex=\(hexPreview)")
            }
        }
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

    private func handleUniversalAck(_ payload: Data) async {
        if payload.count <= 16 {
            let hex = payload.map { String(format: "%02X", $0) }.joined(separator: " ")
            await logger.log(.debug, category: "Protocol", "RX SPP ack id=66 payload=\(hex)")
        }

        if payload.count >= 2 {
            let start = payload.startIndex
            let acknowledgedId = payload[start]
            let acknowledgedValue = payload[start + 1]

            if let targetCmd = SamsungMessageID(rawValue: acknowledgedId) {
                switch targetCmd {
                case .equalizer:
                    if let confirmedPreset = EqualizerPreset(rawValue: acknowledgedValue) {
                        awaitingEqualizerAck = false
                        updateEqualizer(
                            currentState.equalizer.updating(
                                activePreset: .known(confirmedPreset),
                                lastDSPCommandAcknowledged: true
                            )
                        )
                        return
                    }
                case .noiseControls:
                    if let confirmedMode = NoiseControlMode(rawValue: acknowledgedValue) {
                        updateNoiseControl(currentState.noiseControl.updating(mode: .known(confirmedMode)))
                    }
                case .noiseReductionLevel:
                    let level = NoiseControlCommands.clamp(Int(acknowledgedValue), to: NoiseControlSettings.ancLevelRange)
                    updateNoiseControl(currentState.noiseControl.updating(ancLevel: .known(level)))
                case .setAncWithOneEarbud:
                    updateNoiseControl(currentState.noiseControl.updating(noiseControlsWithOneEarbud: .known(acknowledgedValue != 0)))
                case .lockTouchpad:
                    // SM-R630 LOCK_TOUCHPAD byte 0 is !lockAll (`0` = locked, `1` = unlocked).
                    updateTouchControls(currentState.touchControls.updating(touchpadLocked: .known(acknowledgedValue == 0)))
                case .setTouchpadOption:
                    if payload.count >= 3 {
                        let leftRaw = acknowledgedValue
                        let rightRaw = payload[start + 2]
                        updateTouchControls(
                            currentState.touchControls.updating(
                                leftTouchHold: TouchHoldAction(rawValue: leftRaw).map { .known($0) } ?? .unknown,
                                rightTouchHold: TouchHoldAction(rawValue: rightRaw).map { .known($0) } ?? .unknown,
                                rawLeftTouchHoldNibble: .some(leftRaw),
                                rawRightTouchHoldNibble: .some(rightRaw)
                            )
                        )
                    }
                default:
                    break
                }
            }
        }

        if awaitingEqualizerAck, currentState.equalizer.activePreset != .unknown {
            awaitingEqualizerAck = false
            updateEqualizer(currentState.equalizer.updating(lastDSPCommandAcknowledged: true))
        }
    }

    private func publishState(_ newState: DeviceState) {
        currentState = newState
        stateContinuation?.yield(newState)
    }
}
