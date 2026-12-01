import Foundation
@testable import BudsBar

/// Deterministic, actor-isolated mock RFCOMM transport for automated unit and concurrency tests.
/// Lives exclusively in the test target and is never exposed as real device telemetry.
actor MockBluetoothTransport: RFCOMMTransportProtocol {
    private var continuation: AsyncStream<TransportEvent>.Continuation?
    nonisolated let events: AsyncStream<TransportEvent>

    private(set) var isConnected: Bool = false
    private(set) var lastConnectedAddress: String?
    private(set) var lastRequestedUUIDs: [String] = []
    private(set) var sentPayloads: [Data] = []
    private var nextConnectError: TransportError?

    init() {
        var capturedContinuation: AsyncStream<TransportEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation
    }

    func setNextConnectError(_ error: TransportError?) {
        nextConnectError = error
    }

    func connect(deviceAddress: String, serviceUUIDs: [String]) async throws {
        lastConnectedAddress = deviceAddress
        lastRequestedUUIDs = serviceUUIDs

        if let error = nextConnectError {
            nextConnectError = nil
            continuation?.yield(.stateChanged(.failed(reason: "\(error)")))
            throw error
        }

        isConnected = true
        continuation?.yield(.stateChanged(.connected(deviceName: "Galaxy Buds3 Pro")))
    }

    func disconnect() async {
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
