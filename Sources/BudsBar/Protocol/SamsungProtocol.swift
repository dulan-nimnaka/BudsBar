import Foundation

/// Verified Samsung Galaxy Buds3 Pro (SM-R630) SPP message identifiers.
/// Strictly scoped to supported Galaxy Buds3 Pro commands.
public enum SamsungMessageID: UInt8, Sendable, Equatable, CaseIterable {
    // Status, Identity & Handshake
    case debugGetVersion = 36
    case debugBuildInfo = 40
    case debugSerialNumber = 41
    case ack = 66
    case resp = 81
    case statusUpdated = 96
    case extendedStatusUpdated = 97
    case versionInfo = 99
    case managerInfo = 136

    // Equalizer (Samsung DSP)
    case customEqualizeRecv = 105
    case equalizer = 134
    case customEqualizeSend = 137

    // Noise Cancellation & Listening Controls
    case setCallPathControl = 110
    case setAncWithOneEarbud = 111
    case noiseControlsUpdate = 119
    case noiseControls = 120
    case setDetectConversations = 122
    case setDetectConversationsDuration = 123
    case customizeAmbientSound = 130
    case noiseReductionLevel = 131
    case ambientVolume = 132
    case setSidetone = 139
    case extraHighAmbient = 150

    // Earbud Touch / Pinch Customisation & Multipoint
    case setTouchAndHoldNoiseControls = 121
    case lockTouchpad = 144
    case touchUpdated = 145
    case setTouchpadOption = 146
    case otherOption = 147
    case setSeamlessConnection = 175

    // Find My Earbuds
    case findMyEarbudsStart = 160
    case findMyEarbudsStop = 161
    case muteEarbud = 162
    case findMyEarbudsOnWearingStart = 166
}

/// Validates outgoing SPP commands against the SM-R630 allow-list and safety gates.
public enum SamsungProtocolValidator: Sendable {
    /// Samsung FOTA (firmware flashing) opcode range strictly blocked while flashing is disabled.
    public static let fotaOpcodeRange: ClosedRange<UInt8> = 176...190

    /// Explicit outgoing command allow-list for Galaxy Buds3 Pro (SM-R630).
    public static let allowedOutgoingMessageIDs: Set<UInt8> = [
        SamsungMessageID.debugGetVersion.rawValue,
        SamsungMessageID.debugBuildInfo.rawValue,
        SamsungMessageID.debugSerialNumber.rawValue,
        SamsungMessageID.versionInfo.rawValue,
        SamsungMessageID.managerInfo.rawValue,
        SamsungMessageID.customEqualizeRecv.rawValue,
        SamsungMessageID.equalizer.rawValue,
        SamsungMessageID.customEqualizeSend.rawValue,
        SamsungMessageID.setCallPathControl.rawValue,
        SamsungMessageID.setAncWithOneEarbud.rawValue,
        SamsungMessageID.noiseControls.rawValue,
        SamsungMessageID.setDetectConversations.rawValue,
        SamsungMessageID.setDetectConversationsDuration.rawValue,
        SamsungMessageID.customizeAmbientSound.rawValue,
        SamsungMessageID.noiseReductionLevel.rawValue,
        SamsungMessageID.ambientVolume.rawValue,
        SamsungMessageID.setSidetone.rawValue,
        SamsungMessageID.extraHighAmbient.rawValue,
        SamsungMessageID.setTouchAndHoldNoiseControls.rawValue,
        SamsungMessageID.lockTouchpad.rawValue,
        SamsungMessageID.setTouchpadOption.rawValue,
        SamsungMessageID.setSeamlessConnection.rawValue,
        SamsungMessageID.findMyEarbudsStart.rawValue,
        SamsungMessageID.findMyEarbudsStop.rawValue,
        SamsungMessageID.muteEarbud.rawValue,
        SamsungMessageID.findMyEarbudsOnWearingStart.rawValue
    ]

    public static func validateOutgoing(
        _ message: SPPMessage,
        capabilities: Buds3ProCapabilities = .buds3ProDefault
    ) throws {
        if fotaOpcodeRange.contains(message.messageId), !capabilities.firmwareFlashingEnabled {
            throw SPPProtocolError.fotaCommandBlocked(message.messageId)
        }
        guard allowedOutgoingMessageIDs.contains(message.messageId) else {
            throw SPPProtocolError.unsupportedOutgoingMessageId(message.messageId)
        }
        guard message.payload.count <= SPPFramingConstants.maximumPayloadBytes else {
            throw SPPProtocolError.payloadTooLarge(message.payload.count)
        }
    }
}

/// Actor-isolated serial command queue enforcing ordered SPP request/response transactions,
/// outgoing safety validation, per-command timeout watchdogs, and clean cancellation on disconnect.
public actor SerialCommandQueue {
    public typealias RawSender = @Sendable (Data) async throws -> Void

    private struct PendingRequest {
        let id: UUID
        let message: SPPMessage
        let expectedResponseId: UInt8?
        let timeout: Duration
        let continuation: CheckedContinuation<SPPMessage?, Error>
    }

    private let sender: RawSender
    private let capabilities: Buds3ProCapabilities
    private let defaultTimeout: Duration

    private var queue: [PendingRequest] = []
    private var activeRequest: PendingRequest?
    private var activeTimeoutTask: Task<Void, Never>?

    public init(
        capabilities: Buds3ProCapabilities = .buds3ProDefault,
        defaultTimeout: Duration = .seconds(3),
        sender: @escaping RawSender
    ) {
        self.capabilities = capabilities
        self.defaultTimeout = defaultTimeout
        self.sender = sender
    }

    /// Validates, encodes, and sends an outgoing SPP message in strict FIFO order.
    /// If `expectedResponseId` is provided, waits until a matching incoming message arrives or times out.
    @discardableResult
    public func enqueue(
        _ message: SPPMessage,
        expectingResponseId expectedResponseId: UInt8? = nil,
        timeout: Duration? = nil
    ) async throws -> SPPMessage? {
        try SamsungProtocolValidator.validateOutgoing(message, capabilities: capabilities)
        // Validate encoding upfront before entering the queue.
        _ = try SPPMessageEncoder.encode(message)

        return try await withCheckedThrowingContinuation { continuation in
            let request = PendingRequest(
                id: UUID(),
                message: message,
                expectedResponseId: expectedResponseId,
                timeout: timeout ?? defaultTimeout,
                continuation: continuation
            )
            queue.append(request)
            processNextIfIdle()
        }
    }

    /// Delivers a parsed incoming message to complete the active awaited transaction if it matches.
    public func handleIncoming(_ message: SPPMessage) {
        guard let active = activeRequest,
              let expectedId = active.expectedResponseId,
              message.messageId == expectedId else {
            return
        }

        activeTimeoutTask?.cancel()
        activeTimeoutTask = nil
        activeRequest = nil
        active.continuation.resume(returning: message)
        processNextIfIdle()
    }

    /// Cancels the active transaction and all queued commands (for disconnect or shutdown).
    public func cancelAll(error: Error = SPPProtocolError.cancelled) {
        activeTimeoutTask?.cancel()
        activeTimeoutTask = nil

        if let active = activeRequest {
            activeRequest = nil
            active.continuation.resume(throwing: error)
        }

        let pending = queue
        queue.removeAll()
        for item in pending {
            item.continuation.resume(throwing: error)
        }
    }

    private func processNextIfIdle() {
        guard activeRequest == nil, !queue.isEmpty else { return }

        let next = queue.removeFirst()
        activeRequest = next

        Task { [weak self] in
            await self?.execute(next)
        }
    }

    private func execute(_ request: PendingRequest) async {
        do {
            let encoded = try SPPMessageEncoder.encode(request.message)
            try await sender(encoded)

            guard activeRequest?.id == request.id else { return }

            if request.expectedResponseId == nil {
                activeRequest = nil
                request.continuation.resume(returning: nil)
                processNextIfIdle()
                return
            }

            let requestID = request.id
            let timeout = request.timeout
            activeTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                await self?.expireActiveRequestIfMatching(id: requestID)
            }
        } catch {
            guard activeRequest?.id == request.id else { return }
            activeTimeoutTask?.cancel()
            activeTimeoutTask = nil
            activeRequest = nil
            request.continuation.resume(throwing: error)
            processNextIfIdle()
        }
    }

    private func expireActiveRequestIfMatching(id: UUID) {
        guard let active = activeRequest, active.id == id else { return }
        activeTimeoutTask = nil
        activeRequest = nil
        active.continuation.resume(throwing: SPPProtocolError.timeout)
        processNextIfIdle()
    }
}
