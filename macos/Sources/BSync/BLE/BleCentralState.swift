import Foundation

enum BleConnectionStatus: Equatable, Sendable {
    case bluetoothOff
    case unauthorized
    case unsupported
    case scanning
    case disconnectedScanning
    case connecting(deviceName: String)
    case connected(deviceName: String)

    var label: String {
        switch self {
        case .bluetoothOff:
            return "Bluetooth Off — Waiting"
        case .unauthorized:
            return "Bluetooth Unauthorized"
        case .unsupported:
            return "BLE Unsupported"
        case .scanning:
            return "Scanning for BSync"
        case .disconnectedScanning:
            return "Disconnected — Scanning..."
        case .connecting(let name):
            return "Connecting to \(name)"
        case .connected(let name):
            return "Connected to \(name)"
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

struct DiscoveredBSyncDevice: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let rssi: Int
    let isPairedTarget: Bool
}
