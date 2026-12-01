import Foundation
@preconcurrency import IOBluetooth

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

/// Dedicated background RunLoop executor required by `IOBluetoothRFCOMMChannel`,
/// which delivers `rfcommChannelData` / `rfcommChannelClosed` callbacks via `NSPort`
/// attached to the opening thread's `RunLoop`.
/// All `IOBluetoothDevice` and `IOBluetoothRFCOMMChannel` calls run on this single
/// background RunLoop thread — never on `@MainActor` and never on a RunLoop-less GCD queue.
private final class RFCOMMRunLoopExecutor: @unchecked Sendable {
    private let lock = NSLock()
    private var thread: Thread?
    private var cfRunLoop: CFRunLoop?

    func perform(_ block: @escaping @Sendable () -> Void) {
        let targetRunLoop = ensureRunLoop()
        CFRunLoopPerformBlock(targetRunLoop, CFRunLoopMode.defaultMode.rawValue) {
            block()
        }
        CFRunLoopWakeUp(targetRunLoop)
    }

    private func ensureRunLoop() -> CFRunLoop {
        lock.lock()
        if let existing = cfRunLoop {
            lock.unlock()
            return existing
        }

        let ready = DispatchSemaphore(value: 0)

        let worker = Thread { [self] in
            let currentCFRunLoop = CFRunLoopGetCurrent()
            let keepAlivePort = Port()
            RunLoop.current.add(keepAlivePort, forMode: .default)
            self.cfRunLoop = currentCFRunLoop
            ready.signal()
            CFRunLoopRun()
        }
        worker.name = "com.budsbar.bluetooth.rfcomm.runloop"
        worker.qualityOfService = .userInitiated
        worker.start()

        ready.wait()
        let startedRunLoop = cfRunLoop!
        self.thread = worker
        lock.unlock()
        return startedRunLoop
    }
}

/// Production Classic Bluetooth RFCOMM/SPP transport confined to a dedicated background RunLoop.
/// Never invokes blocking `IOBluetooth` calls on `@MainActor`.
public final class IOBluetoothRFCOMMTransport: RFCOMMTransportProtocol, Sendable {
    public let events: AsyncStream<TransportEvent>

    private let executor = RFCOMMRunLoopExecutor()
    private let stateBox: RFCOMMStateBox

    public init() {
        var capturedContinuation: AsyncStream<TransportEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.stateBox = RFCOMMStateBox(executor: executor, continuation: capturedContinuation)
    }

    public func connect(deviceAddress: String, serviceUUIDs: [String]) async throws {
        guard !deviceAddress.isEmpty else {
            throw TransportError.deviceNotFound
        }
        guard !serviceUUIDs.isEmpty else {
            throw TransportError.serviceNotFound
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            executor.perform { [stateBox] in
                do {
                    try stateBox.openChannel(deviceAddress: deviceAddress, serviceUUIDs: serviceUUIDs)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func disconnect() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            executor.perform { [stateBox] in
                stateBox.closeChannel(notifyDisconnect: true, reason: nil)
                continuation.resume()
            }
        }
    }

    public func send(_ data: Data) async throws {
        guard !data.isEmpty else { return }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            executor.perform { [stateBox] in
                do {
                    try stateBox.write(data)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// RunLoop-confined Objective-C delegate and `IOBluetooth` channel owner.
/// All mutable state (`device`, `channel`) is read and mutated exclusively on `executor`'s RunLoop thread.
private final class RFCOMMStateBox: NSObject, IOBluetoothRFCOMMChannelDelegate, @unchecked Sendable {
    private let executor: RFCOMMRunLoopExecutor
    private let continuation: AsyncStream<TransportEvent>.Continuation?
    private var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?

    init(executor: RFCOMMRunLoopExecutor, continuation: AsyncStream<TransportEvent>.Continuation?) {
        self.executor = executor
        self.continuation = continuation
        super.init()
    }

    func openChannel(deviceAddress: String, serviceUUIDs: [String]) throws {
        closeChannel(notifyDisconnect: false, reason: nil)

        guard let btDevice = IOBluetoothDevice(addressString: deviceAddress) else {
            throw TransportError.deviceNotFound
        }

        let displayName = btDevice.name ?? "Galaxy Buds3 Pro"
        continuation?.yield(.stateChanged(.connecting(deviceName: displayName)))

        if !btDevice.isConnected() {
            // Use an 8-second page timeout instead of macOS's 20-second default openConnection()
            // so unreachable/closed-case earbuds fail fast with a clear timeout.
            let openStatus = btDevice.openConnection(nil, withPageTimeout: 8000, authenticationRequired: false)
            if openStatus != kIOReturnSuccess {
                throw mapIOReturn(openStatus, context: "openConnection")
            }
        }

        // Resolve Samsung SPP channel from cached SDP records first; if absent (e.g., only A2DP/HFP cached),
        // force a fresh SDP query and resolve again.
        var resolvedChannelID = resolveRFCOMMChannelID(on: btDevice, candidateUUIDs: serviceUUIDs)
        if resolvedChannelID == nil {
            _ = btDevice.performSDPQuery(nil)
            resolvedChannelID = resolveRFCOMMChannelID(on: btDevice, candidateUUIDs: serviceUUIDs)
        }

        guard let channelID = resolvedChannelID else {
            throw TransportError.serviceNotFound
        }

        var openedChannel: IOBluetoothRFCOMMChannel?
        let rfcommStatus = btDevice.openRFCOMMChannelSync(
            &openedChannel,
            withChannelID: channelID,
            delegate: self
        )

        guard rfcommStatus == kIOReturnSuccess, let activeChannel = openedChannel else {
            throw mapIOReturn(rfcommStatus, context: "openRFCOMMChannelSync")
        }

        self.device = btDevice
        self.channel = activeChannel
        continuation?.yield(.stateChanged(.connected(deviceName: displayName)))
    }

    func closeChannel(notifyDisconnect: Bool, reason: String?) {
        if let activeChannel = channel {
            activeChannel.setDelegate(nil)
            activeChannel.close()
        }
        channel = nil
        device = nil

        if notifyDisconnect {
            continuation?.yield(.disconnected(reason: reason))
            continuation?.yield(.stateChanged(.disconnected))
        }
    }

    func write(_ data: Data) throws {
        guard let activeChannel = channel, activeChannel.isOpen() else {
            throw TransportError.notConnected
        }

        // Send in bounded chunks <= 1024 bytes to stay well within UInt16 and RFCOMM MTU limits.
        let chunkLimit = 1024
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = min(offset + chunkLimit, data.endIndex)
            var slice = Data(data[offset..<end])
            let count = slice.count
            let status: IOReturn = slice.withUnsafeMutableBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return kIOReturnBadArgument
                }
                return activeChannel.writeSync(baseAddress, length: UInt16(count))
            }
            if status != kIOReturnSuccess {
                throw TransportError.writeFailed("IOReturn \(status)")
            }
            offset = end
        }
    }

    private func resolveRFCOMMChannelID(
        on device: IOBluetoothDevice,
        candidateUUIDs: [String]
    ) -> BluetoothRFCOMMChannelID? {
        for uuidString in candidateUUIDs {
            guard let sdpUUID = makeSDPUUID(from: uuidString) else { continue }
            guard let serviceRecord = device.getServiceRecord(for: sdpUUID) else { continue }
            var channelID: BluetoothRFCOMMChannelID = 0
            if serviceRecord.getRFCOMMChannelID(&channelID) == kIOReturnSuccess, channelID != 0 {
                return channelID
            }
        }
        return nil
    }

    private func makeSDPUUID(from uuidString: String) -> IOBluetoothSDPUUID? {
        guard let parsed = UUID(uuidString: uuidString) else { return nil }
        var bytes = parsed.uuid
        return withUnsafeBytes(of: &bytes) { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return nil }
            return IOBluetoothSDPUUID(bytes: baseAddress, length: 16)
        }
    }

    private func mapIOReturn(_ status: IOReturn, context: String) -> TransportError {
        if status == kIOReturnBusy || status == kIOReturnExclusiveAccess {
            return .channelBusy
        }
        if status == kIOReturnTimeout || status == kIOReturnNotResponding {
            return .timeout
        }
        let hex = String(UInt32(bitPattern: status), radix: 16, uppercase: true)
        return .connectionFailed("\(context) failed (IOReturn 0x\(hex))")
    }

    // MARK: - IOBluetoothRFCOMMChannelDelegate

    func rfcommChannelData(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        data dataPointer: UnsafeMutableRawPointer!,
        length dataLength: Int
    ) {
        guard let dataPointer, SecurityGuard.isValidIncomingChunkLength(dataLength) else { return }
        let copied = Data(bytes: dataPointer, count: dataLength)
        continuation?.yield(.receivedData(copied))
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        // Confine state teardown to the dedicated RunLoop thread even if IOBluetooth
        // delivers a close notification from a different thread.
        executor.perform { [self] in
            self.channel = nil
            self.device = nil
            self.continuation?.yield(.disconnected(reason: "RFCOMM channel closed"))
            self.continuation?.yield(.stateChanged(.disconnected))
        }
    }
}
