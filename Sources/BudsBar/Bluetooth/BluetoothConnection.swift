import Foundation

/// Policy governing per-attempt RFCOMM connection watchdogs and bounded retries.
public struct ConnectionPolicy: Sendable, Equatable {
    public let attemptTimeout: Duration
    public let maxRetryAttempts: Int
    public let retryBaseDelay: Duration

    public init(
        attemptTimeout: Duration = .seconds(35),
        maxRetryAttempts: Int = 2,
        retryBaseDelay: Duration = .milliseconds(1500)
    ) {
        self.attemptTimeout = attemptTimeout
        self.maxRetryAttempts = max(0, maxRetryAttempts)
        self.retryBaseDelay = retryBaseDelay
    }

    public static let production = ConnectionPolicy()
}

/// Actor-isolated connection supervisor that adds per-attempt timeouts, bounded retries,
/// generation guarding, and structured cancellation around any `RFCOMMTransportProtocol`.
public actor BluetoothConnection {
    private let transport: any RFCOMMTransportProtocol
    private let logger: DiagnosticsLogger
    private var policy: ConnectionPolicy

    private var activeGeneration: UInt64 = 0
    private var activeConnectTask: Task<Void, Error>?
    private var isConnectedState: Bool = false

    public nonisolated var events: AsyncStream<TransportEvent> {
        transport.events
    }

    public init(
        transport: any RFCOMMTransportProtocol,
        logger: DiagnosticsLogger,
        policy: ConnectionPolicy = .production
    ) {
        self.transport = transport
        self.logger = logger
        self.policy = policy
    }

    public func updatePolicy(_ newPolicy: ConnectionPolicy) {
        policy = newPolicy
    }

    public func isConnected() -> Bool {
        isConnectedState
    }

    public func markConnected() {
        isConnectedState = true
    }

    public func markDisconnected() {
        isConnectedState = false
    }

    /// Connects to the target device with per-attempt timeout watchdogs and bounded retry backoff.
    public func connect(
        deviceAddress: String,
        serviceUUIDs: [String] = BudsModel.sppServiceUUIDCandidates,
        onStateChange: (@Sendable (ConnectionState) async -> Void)? = nil
    ) async throws {
        activeConnectTask?.cancel()
        activeGeneration &+= 1
        let generation = activeGeneration

        let connectTask = Task<Void, Error> { [transport, logger, policy] in
            var lastError: Error = TransportError.connectionFailed("Unknown connection error")
            let totalAttempts = policy.maxRetryAttempts + 1

            for attemptIndex in 0..<totalAttempts {
                try Task.checkCancellation()

                if attemptIndex > 0 {
                    await onStateChange?(.reconnecting(attempt: attemptIndex, maxAttempts: policy.maxRetryAttempts))
                    await logger.log(
                        .warning,
                        category: "Bluetooth",
                        "Retrying RFCOMM connect (\(attemptIndex)/\(policy.maxRetryAttempts)) for \(deviceAddress)"
                    )
                    let backoff = policy.retryBaseDelay * attemptIndex
                    try await Task.sleep(for: backoff)
                    try Task.checkCancellation()
                } else {
                    await logger.log(.info, category: "Bluetooth", "Starting RFCOMM connect for \(deviceAddress)")
                }

                do {
                    try await Self.runWithTimeout(policy.attemptTimeout) {
                        try await transport.connect(deviceAddress: deviceAddress, serviceUUIDs: serviceUUIDs)
                    }
                    await logger.log(.info, category: "Bluetooth", "RFCOMM channel connected for \(deviceAddress)")
                    return
                } catch is CancellationError {
                    throw TransportError.cancelled
                } catch let transportError as TransportError {
                    lastError = transportError
                    await logger.log(
                        .warning,
                        category: "Bluetooth",
                        "RFCOMM attempt \(attemptIndex + 1)/\(totalAttempts) failed for \(deviceAddress): \(transportError)"
                    )

                    if !Self.isRetryable(transportError) {
                        throw transportError
                    }
                } catch {
                    lastError = error
                    await logger.log(
                        .warning,
                        category: "Bluetooth",
                        "RFCOMM attempt \(attemptIndex + 1)/\(totalAttempts) failed for \(deviceAddress): \(error)"
                    )
                }
            }

            throw lastError
        }

        activeConnectTask = connectTask

        do {
            try await connectTask.value
            guard generation == activeGeneration else {
                await transport.disconnect()
                throw TransportError.cancelled
            }
            isConnectedState = true
            activeConnectTask = nil
        } catch {
            if generation == activeGeneration {
                isConnectedState = false
                activeConnectTask = nil
            }
            throw error
        }
    }

    public func disconnect() async {
        activeGeneration &+= 1
        activeConnectTask?.cancel()
        activeConnectTask = nil
        isConnectedState = false
        await transport.disconnect()
        await logger.log(.info, category: "Bluetooth", "RFCOMM channel disconnected")
    }

    public func send(_ data: Data) async throws {
        guard isConnectedState else {
            throw TransportError.notConnected
        }
        try await transport.send(data)
    }

    private static func isRetryable(_ error: TransportError) -> Bool {
        switch error {
        case .channelBusy, .timeout, .connectionFailed:
            return true
        case .bluetoothUnavailable, .permissionDenied, .deviceNotFound, .serviceNotFound, .notConnected, .writeFailed, .cancelled:
            return false
        }
    }

    private static func runWithTimeout(
        _ timeout: Duration,
        operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw TransportError.timeout
            }

            defer { group.cancelAll() }
            try await group.next()
        }
    }
}
