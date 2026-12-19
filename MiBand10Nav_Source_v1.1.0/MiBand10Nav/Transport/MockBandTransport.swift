import Foundation

/// Fully functional mock BLE transport so the entire UI, mini-map renderer,
/// binary packet framing, chunking, and telemetry bar work without a physical Mi Band 10.
@MainActor
final class MockBandTransport: BandTransport {
    let mode: TransportMode = .mock
    private(set) var state: BandConnectionState = .disconnected {
        didSet { onStateChange?(state) }
    }
    private(set) var discoveredDevices: [BandDeviceInfo] = [] {
        didSet { onDevicesChange?(discoveredDevices) }
    }
    let mtu: Int = 185

    var onStateChange: ((BandConnectionState) -> Void)?
    var onDevicesChange: (([BandDeviceInfo]) -> Void)?
    var onLog: ((LogEntry.Level, String) -> Void)?

    private var scanTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    private var connectedDevice: BandDeviceInfo?

    static let defaultMockDevice = BandDeviceInfo(
        id: UUID(uuidString: "10000000-0000-4000-8000-000000000010") ?? UUID(),
        name: "Mi Band 10",
        rssi: -52,
        advertisedServiceHint: "HyperOS Vela Relay (Mock)",
        isMock: true
    )

    func startScan() {
        stopScan()
        state = .scanning
        onLog?(.ble, "Bắt đầu quét thiết bị giả lập (MockBandTransport)...")

        scanTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }

            let candidates = [
                Self.defaultMockDevice,
                BandDeviceInfo(
                    id: UUID(uuidString: "10000000-0000-4000-8000-000000000011") ?? UUID(),
                    name: "Mi Band 10 Ceramic",
                    rssi: -68,
                    advertisedServiceHint: "HyperOS Vela Relay (Mock)",
                    isMock: true
                )
            ]
            self.discoveredDevices = candidates
            self.onLog?(.info, "Tìm thấy \(candidates.count) thiết bị Mi Band 10 giả lập.")
        }
    }

    func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        if case .scanning = state {
            if let device = connectedDevice {
                state = .connected(deviceName: device.name)
            } else {
                state = .disconnected
            }
        }
    }

    func connect(to device: BandDeviceInfo) {
        stopScan()
        connectTask?.cancel()
        connectedDevice = device
        state = .connecting(deviceName: device.name)
        onLog?(.ble, "Đang bắt tay BLE giả lập với \(device.name) (RSSI \(device.rssi) dBm)...")

        connectTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard !Task.isCancelled else { return }
            self.state = .connected(deviceName: device.name)
            self.onLog?(.info, "Đã kết nối \(device.name) — MTU \(self.mtu) bytes (Mock).")
        }
    }

    func disconnect() {
        scanTask?.cancel()
        connectTask?.cancel()
        connectedDevice = nil
        state = .disconnected
        onLog?(.ble, "Đã ngắt kết nối MockBandTransport.")
    }

    func send(packet: BandNavigationPacket) async throws -> BandSendReceipt {
        guard state.isConnected else {
            throw BandTransportError.notConnected
        }

        let start = CFAbsoluteTimeGetCurrent()
        let frame = packet.encodeBinaryFrame()
        let chunks = BandNavigationPacket.chunkFrame(frame, mtu: mtu)

        // Simulate realistic BLE 5.x throughput (~1.4–2.2 ms per chunk + small handshake jitter)
        let simulatedMs = Double(chunks.count) * 1.65 + Double.random(in: 2.0...6.5)
        let sleepNs = UInt64(max(2_000_000, min(180_000_000, simulatedMs * 1_000_000)))
        try? await Task.sleep(nanoseconds: sleepNs)

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        onLog?(
            .ble,
            "MOCK TX #\(packet.sequenceNumber): \(packet.direction.shortLabel) • \(NavFormatter.distance(packet.distanceMeters)) • \(frame.count) B (\(chunks.count) chunk) trong \(NavFormatter.milliseconds(elapsedMs))"
        )

        return BandSendReceipt(
            framedBytes: frame.count,
            chunksSent: chunks.count,
            elapsedMs: elapsedMs
        )
    }
}
