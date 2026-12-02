import Foundation
@preconcurrency import CoreBluetooth
@preconcurrency import IOBluetooth

/// Represents macOS Bluetooth TCC permission status without initiating active BLE scans.
public enum BluetoothPermissionStatus: Sendable, Equatable {
    case authorized
    case denied
    case restricted
    case notDetermined
    case unknown

    public var displayLabel: String {
        switch self {
        case .authorized:
            return "Authorized"
        case .denied:
            return "Denied — Enable in System Settings → Privacy & Security → Bluetooth"
        case .restricted:
            return "Restricted by system policy"
        case .notDetermined:
            return "Not yet requested"
        case .unknown:
            return "Unknown"
        }
    }
}

/// Immutable, Sendable snapshot of a paired Classic Bluetooth device discovered via IOBluetooth.
public struct DiscoveredBluetoothDevice: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let address: String
    public let model: BudsModel
    public let isConnected: Bool
    public let isPaired: Bool

    public init(
        name: String,
        address: String,
        model: BudsModel,
        isConnected: Bool,
        isPaired: Bool = true
    ) {
        self.id = address.isEmpty ? name : address.lowercased()
        self.name = name
        self.address = address
        self.model = model
        self.isConnected = isConnected
        self.isPaired = isPaired
    }

    public var isSupportedBuds3Pro: Bool {
        model == .galaxyBuds3Pro
    }
}

/// Abstraction decoupling Classic Bluetooth device discovery from IOBluetooth for deterministic tests.
public protocol DeviceDiscoveryProtocol: Sendable {
    func permissionStatus() -> BluetoothPermissionStatus
    func pairedDevices() async -> [DiscoveredBluetoothDevice]
    func pairedBuds3ProDevices() async -> [DiscoveredBluetoothDevice]
}

public extension DeviceDiscoveryProtocol {
    func pairedBuds3ProDevices() async -> [DiscoveredBluetoothDevice] {
        let supported = await pairedDevices().filter(\.isSupportedBuds3Pro)
        var deduplicated: [String: DiscoveredBluetoothDevice] = [:]
        for device in supported {
            if let existing = deduplicated[device.id] {
                if !existing.isConnected && device.isConnected {
                    deduplicated[device.id] = device
                }
            } else {
                deduplicated[device.id] = device
            }
        }
        return deduplicated.values.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected {
                return lhs.isConnected && !rhs.isConnected
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

/// Production macOS device discovery adapter running IOBluetooth queries off the main thread.
public final class IOBluetoothDeviceDiscovery: DeviceDiscoveryProtocol, Sendable {
    private let queue = DispatchQueue(label: "com.budsbar.bluetooth.discovery", qos: .userInitiated)

    public init() {}

    public func permissionStatus() -> BluetoothPermissionStatus {
        switch CBCentralManager.authorization {
        case .allowedAlways:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .unknown
        }
    }

    public func pairedDevices() async -> [DiscoveredBluetoothDevice] {
        await withCheckedContinuation { continuation in
            queue.async {
                let rawDevices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
                let mapped = rawDevices.map { device in
                    let name = device.name ?? "Unknown Device"
                    let address = device.addressString ?? ""
                    return DiscoveredBluetoothDevice(
                        name: name,
                        address: address,
                        model: BudsModel.detect(from: name),
                        isConnected: device.isConnected(),
                        isPaired: device.isPaired()
                    )
                }
                continuation.resume(returning: mapped)
            }
        }
    }
}
