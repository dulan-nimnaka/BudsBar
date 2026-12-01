import Foundation
@testable import BudsBar

/// Deterministic, actor-isolated mock RFCOMM transport for automated unit and concurrency tests.
/// Lives exclusively in the test target and is never exposed as real device telemetry.
actor MockBluetoothTransport: RFCOMMTransportProtocol {
    private var continuation: AsyncStream<TransportEvent>.Continuation?
    nonisolated let events: AsyncStream<TransportEvent>

    private(set) var isConnected: Bool = false
    private(set) var connectCallCount: Int = 0
    private(set) var disconnectCallCount: Int = 0
    private(set) var lastConnectedAddress: String?
    private(set) var lastRequestedUUIDs: [String] = []
    private(set) var sentPayloads: [Data] = []
    private var queuedConnectErrors: [TransportError] = []
    private var connectDelay: Duration = .zero

    init() {
        var capturedContinuation: AsyncStream<TransportEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation
    }

    func setNextConnectError(_ error: TransportError?) {
        if let error {
            queuedConnectErrors = [error]
        } else {
            queuedConnectErrors = []
        }
    }

    func queueConnectErrors(_ errors: [TransportError]) {
        queuedConnectErrors = errors
    }

    func setConnectDelay(_ delay: Duration) {
        connectDelay = delay
    }

    func connect(deviceAddress: String, serviceUUIDs: [String]) async throws {
        connectCallCount += 1
        lastConnectedAddress = deviceAddress
        lastRequestedUUIDs = serviceUUIDs

        if connectDelay > .zero {
            try await Task.sleep(for: connectDelay)
        }

        if !queuedConnectErrors.isEmpty {
            let error = queuedConnectErrors.removeFirst()
            continuation?.yield(.stateChanged(.failed(reason: "\(error)")))
            throw error
        }

        isConnected = true
        continuation?.yield(.stateChanged(.connected(deviceName: "Galaxy Buds3 Pro")))
    }

    func disconnect() async {
        disconnectCallCount += 1
        isConnected = false
        continuation?.yield(.disconnected(reason: nil))
        continuation?.yield(.stateChanged(.disconnected))
    }

    func send(_ data: Data) async throws {
        guard isConnected else {
            throw TransportError.notConnected
        }
        sentPayloads.append(data)
    }

    func simulateIncomingData(_ data: Data) {
        continuation?.yield(.receivedData(data))
    }

    func simulateUnexpectedDisconnect(reason: String) {
        isConnected = false
        continuation?.yield(.disconnected(reason: reason))
        continuation?.yield(.stateChanged(.disconnected))
    }

    func finishEventStream() {
        continuation?.finish()
    }
}
