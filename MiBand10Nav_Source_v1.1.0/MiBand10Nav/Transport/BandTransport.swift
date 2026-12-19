import Foundation

// MARK: - Connection State & Discovered Device

enum BandConnectionState: Equatable {
    case disconnected
    case scanning
    case connecting(deviceName: String)
    case connected(deviceName: String)
    case reconnecting(deviceName: String, attempt: Int)
    case failed(reason: String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var badgeText: String {
        switch self {
        case .disconnected:
            return "Chưa kết nối"
        case .scanning:
            return "Đang quét BLE..."
        case .connecting(let name):
            return "Đang kết nối \(name)..."
        case .connected(let name):
            return "Đã kết nối \(name)"
        case .reconnecting(let name, let attempt):
            return "Kết nối lại \(name) (#\(attempt))"
        case .failed(let reason):
            return "Lỗi: \(reason)"
        }
    }
}

struct BandDeviceInfo: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
    let advertisedServiceHint: String
    let isMock: Bool
}

struct DiscoveredGATTCharacteristic: Identifiable, Equatable {
    var id: String { "\(serviceUUID)_\(characteristicUUID)" }
    let serviceUUID: String
    let characteristicUUID: String
    let canWrite: Bool
    let canWriteWithoutResponse: Bool
    let canNotify: Bool

    var propertiesSummary: String {
        var tags: [String] = []
        if canWrite { tags.append("W") }
        if canWriteWithoutResponse { tags.append("W-NR") }
        if canNotify { tags.append("N") }
        return tags.isEmpty ? "R" : tags.joined(separator: " • ")
    }

    var isWritable: Bool {
        canWrite || canWriteWithoutResponse
    }
}

struct BandSendReceipt: Equatable {
    let framedBytes: Int
    let chunksSent: Int
    let elapsedMs: Double
}

enum BandTransportError: LocalizedError {
    case notConnected
    case bluetoothUnavailable(String)
    case characteristicMissing(String)
    case sendFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Chưa kết nối thiết bị Mi Band 10."
        case .bluetoothUnavailable(let detail):
            return "Bluetooth chưa sẵn sàng: \(detail)"
        case .characteristicMissing(let uuid):
            return "Không tìm thấy characteristic: \(uuid)"
        case .sendFailed(let reason):
            return "Gửi gói BLE thất bại: \(reason)"
        }
    }
}

// MARK: - Transport Protocol

@MainActor
protocol BandTransport: AnyObject {
    var mode: TransportMode { get }
    var state: BandConnectionState { get }
    var discoveredDevices: [BandDeviceInfo] { get }
    var mtu: Int { get }

    var onStateChange: ((BandConnectionState) -> Void)? { get set }
    var onDevicesChange: (([BandDeviceInfo]) -> Void)? { get set }
    var onLog: ((LogEntry.Level, String) -> Void)? { get set }

    func startScan()
    func stopScan()
    func connect(to device: BandDeviceInfo)
    func disconnect()
    func send(packet: BandNavigationPacket) async throws -> BandSendReceipt
}
