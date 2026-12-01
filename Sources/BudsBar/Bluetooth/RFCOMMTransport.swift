import Foundation

/// Errors raised by the Bluetooth RFCOMM transport layer.
public enum TransportError: Error, Sendable, Equatable {
    case bluetoothUnavailable
    case permissionDenied
    case deviceNotFound
    case serviceNotFound
    case connectionFailed(String)
    case channelBusy
    case notConnected
    case timeout
    case writeFailed(String)
    case cancelled
}

/// Asynchronous events emitted by an RFCOMM transport implementation.
public enum TransportEvent: Sendable, Equatable {
    case stateChanged(ConnectionState)
    case receivedData(Data)
    case disconnected(reason: String?)
}

/// Abstraction boundary decoupling raw Bluetooth I/O (IOBluetooth) from
/// protocol framing, parsing, and automated test transports.
public protocol RFCOMMTransportProtocol: Sendable {
    var events: AsyncStream<TransportEvent> { get }
    func connect(deviceAddress: String, serviceUUIDs: [String]) async throws
    func disconnect() async
    func send(_ data: Data) async throws
}
