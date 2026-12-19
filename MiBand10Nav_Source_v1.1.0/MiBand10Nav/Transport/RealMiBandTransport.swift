import Foundation
import CoreBluetooth

/// Isolated CoreBluetooth adapter for Xiaomi Mi Band 10 (HyperOS / Vela).
///
/// Includes:
/// - Configurable Service & Write Characteristic UUIDs persisted in UserDefaults
/// - Live GATT Explorer discovering ALL services & characteristics on connected peripherals
/// - One-tap binding of any writable characteristic to stream framed `BandNavigationPacket` chunks
/// - Exact binary framing matching `VelaWatchApp/src/common/packet_decoder.js`
@MainActor
final class RealMiBandTransport: NSObject, BandTransport {
    let mode: TransportMode = .real
    private(set) var state: BandConnectionState = .disconnected {
        didSet { onStateChange?(state) }
    }
    private(set) var discoveredDevices: [BandDeviceInfo] = [] {
        didSet { onDevicesChange?(discoveredDevices) }
    }
    private(set) var discoveredCharacteristics: [DiscoveredGATTCharacteristic] = [] {
        didSet { onCharacteristicsChange?(discoveredCharacteristics) }
    }
    private(set) var activeWriteCharacteristicUUID: String? {
        didSet { onActiveCharacteristicChange?(activeWriteCharacteristicUUID) }
    }
    private(set) var mtu: Int = 182

    var onStateChange: ((BandConnectionState) -> Void)?
    var onDevicesChange: (([BandDeviceInfo]) -> Void)?
    var onCharacteristicsChange: (([DiscoveredGATTCharacteristic]) -> Void)?
    var onActiveCharacteristicChange: ((String?) -> Void)?
    var onRpkListChange: (([XiaomiRpkAppInfo]) -> Void)?
    var onRpkInstallProgress: ((String) -> Void)?
    var onWatchAppBecameOnline: ((String) -> Void)?
    var onLog: ((LogEntry.Level, String) -> Void)?

    var autoOpenWatchAppOnNavigation: Bool = true
    var displayConfig: BandDisplayConfig = BandDisplayConfig()
    var isWatchAppReady: Bool {
        bleV2Session?.isDefaultWatchAppReady == true
    }

    // MARK: - Isolated Proprietary GATT / Relay Hooks
    enum ProprietaryUUIDs {
        static let xiaomiWearableService = CBUUID(string: "FEE0")
        static let defaultRelayService = "000018F0-0000-1000-8000-00805F9B34FB"
        static let defaultRelayWrite = "00002AF1-0000-1000-8000-00805F9B34FB"
    }

    private enum DefaultsKeys {
        static let serviceUUID = "miband10nav.real.serviceUUID"
        static let writeUUID = "miband10nav.real.writeUUID"
    }

    var customServiceUUIDString: String {
        get { UserDefaults.standard.string(forKey: DefaultsKeys.serviceUUID) ?? ProprietaryUUIDs.defaultRelayService }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: DefaultsKeys.serviceUUID) }
    }

    var customWriteUUIDString: String {
        get { UserDefaults.standard.string(forKey: DefaultsKeys.writeUUID) ?? ProprietaryUUIDs.defaultRelayWrite }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: DefaultsKeys.writeUUID) }
    }

    /// When true, displays every nearby advertising BLE device (helpful if Mi Band 10 hides its name).
    var showAllDevices: Bool = false

    private var centralManager: CBCentralManager?
    private var peripheralsById: [UUID: CBPeripheral] = [:]
    private var characteristicsByKey: [String: CBCharacteristic] = [:]
    private var activePeripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var miWearRXCharacteristic: CBCharacteristic?
    private var miWearTXCharacteristic: CBCharacteristic?
    private var bleV2Session: MiWearBLEV2Session?
    private var txSliceQueue: [Data] = []
    private var pendingScan = false
    private var pendingPeripheralID: UUID?
    private(set) var lastTargetPeripheralID: UUID?

    var authKeyHex: String? {
        didSet {
            if let key16 = authKeyHex.flatMap({ MiWearProtocol.parseAuthKey(hex: $0) }) {
                bleV2Session?.updateAuthKey(key16)
            }
        }
    }

    override init() {
        super.init()
    }

    private func ensureCentral() -> CBCentralManager {
        if let centralManager { return centralManager }
        let manager = CBCentralManager(delegate: self, queue: .main)
        self.centralManager = manager
        return manager
    }

    func startScan() {
        let central = ensureCentral()
        discoveredDevices = []
        peripheralsById = [:]

        guard central.state == .poweredOn else {
            pendingScan = true
            state = .scanning
            onLog?(.warn, "Đang chờ Bluetooth bật (trạng thái hiện tại: \(central.state.rawValue))...")
            return
        }

        pendingScan = false
        state = .scanning
        onLog?(.ble, "Đang tìm thiết bị Mi Band 10 đã kết nối sẵn và quét BLE xung quanh...")

        // 1. IMPORTANT: If Mi Band 10 is already paired with Mi Fitness, it stops advertising!
        //    Query iOS for already-connected peripherals exposing Xiaomi MiWear privUUIDs
        //    (extracted directly from Mi Fitness `com.xiaomi.miwear.deviceconfig`) and standard services.
        var knownServices: [CBUUID] = [
            CBUUID(string: "1314F006-1000-9000-7000-301291E21220"),
            CBUUID(string: "16186F05-0000-1000-8000-00807F9B34FB"),
            CBUUID(string: "16187F04-0000-1000-8000-00807F9B34FB"),
            CBUUID(string: "FE95"), // Xiaomi Inc.
            ProprietaryUUIDs.xiaomiWearableService,
            CBUUID(string: "FEE1"),
            CBUUID(string: "FEE7"),
            CBUUID(string: "FDAB"),
            CBUUID(string: "180A"), // Device Information
            CBUUID(string: "180F"), // Battery Service
            CBUUID(string: "180D"), // Heart Rate
            CBUUID(string: "1800"), // Generic Access
            CBUUID(string: "1801")  // Generic Attribute
        ]
        if let customSvc = CBUUID(optionalString: customServiceUUIDString), !knownServices.contains(customSvc) {
            knownServices.append(customSvc)
        }

        let alreadyConnected = central.retrieveConnectedPeripherals(withServices: knownServices)
        if !alreadyConnected.isEmpty {
            onLog?(.info, "Tìm thấy \(alreadyConnected.count) thiết bị BLE đang kết nối sẵn với iPhone.")
            for peripheral in alreadyConnected {
                let displayName = peripheral.name?.isEmpty == false ? peripheral.name! : "BLE Đã kết nối (\(peripheral.identifier.uuidString.prefix(6)))"
                let shouldShow = showAllDevices || isCandidateName(displayName)
                guard shouldShow else { continue }

                peripheralsById[peripheral.identifier] = peripheral
                let info = BandDeviceInfo(
                    id: peripheral.identifier,
                    name: displayName,
                    rssi: 0,
                    advertisedServiceHint: "Đã kết nối với iOS (Mi Fitness)",
                    isMock: false
                )
                if !discoveredDevices.contains(where: { $0.id == info.id }) {
                    discoveredDevices.append(info)
                }
            }
        }

        // 2. Also scan nearby advertising BLE peripherals
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func stopScan() {
        pendingScan = false
        centralManager?.stopScan()
        if case .scanning = state {
            if let name = activePeripheral?.name {
                state = .connected(deviceName: name)
            } else {
                state = .disconnected
            }
        }
    }

    func connectByPeripheralID(_ uuid: UUID) {
        lastTargetPeripheralID = uuid
        if let active = activePeripheral, active.identifier == uuid, state.isConnected, bleV2Session?.state.isAuthenticated == true {
            onLog?(.info, "Đã kết nối và xác thực BLE V2 sẵn với \(active.name ?? "Mi Band 10").")
            return
        }

        let central = ensureCentral()
        guard central.state == .poweredOn else {
            pendingPeripheralID = uuid
            state = .connecting(deviceName: "Mi Band 10")
            onLog?(.warn, "Đang chờ Bluetooth bật để kết nối thẳng UUID \(uuid.uuidString)...")
            return
        }

        pendingPeripheralID = nil
        let peripherals = central.retrievePeripherals(withIdentifiers: [uuid])
        guard let peripheral = peripherals.first else {
            onLog?(.warn, "iOS chưa tìm thấy peripheral với UUID \(uuid.uuidString). Đang chuyển sang quét BLE...")
            startScan()
            return
        }

        stopScan()
        bleV2Session = nil
        miWearRXCharacteristic = nil
        miWearTXCharacteristic = nil
        peripheralsById[peripheral.identifier] = peripheral
        activePeripheral = peripheral
        peripheral.delegate = self
        discoveredCharacteristics = []
        characteristicsByKey = [:]
        writeCharacteristic = nil
        activeWriteCharacteristicUUID = nil

        let displayName = peripheral.name?.isEmpty == false ? peripheral.name! : "Mi Band 10"
        state = .connecting(deviceName: displayName)
        onLog?(.ble, "Kết nối trực tiếp qua peripheralID \(uuid.uuidString)...")
        central.connect(peripheral, options: nil)
    }

    func connect(to device: BandDeviceInfo) {
        stopScan()
        guard !device.isMock else {
            onLog?(.warn, "Bỏ qua thiết bị Mock khi đang ở chế độ BLE thật.")
            return
        }
        guard let peripheral = peripheralsById[device.id] else {
            connectByPeripheralID(device.id)
            return
        }

        bleV2Session = nil
        miWearRXCharacteristic = nil
        miWearTXCharacteristic = nil
        activePeripheral = peripheral
        peripheral.delegate = self
        discoveredCharacteristics = []
        characteristicsByKey = [:]
        writeCharacteristic = nil
        activeWriteCharacteristicUUID = nil
        state = .connecting(deviceName: device.name)
        onLog?(.ble, "Đang kết nối CoreBluetooth tới \(device.name)...")
        ensureCentral().connect(peripheral, options: nil)
    }

    func disconnect() {
        stopScan()
        if let activePeripheral {
            centralManager?.cancelPeripheralConnection(activePeripheral)
        }
        bleV2Session?.stopKeepalive()
        txSliceQueue.removeAll()
        activePeripheral = nil
        writeCharacteristic = nil
        miWearRXCharacteristic = nil
        miWearTXCharacteristic = nil
        bleV2Session = nil
        activeWriteCharacteristicUUID = nil
        discoveredCharacteristics = []
        characteristicsByKey = [:]
        state = .disconnected
        onLog?(.ble, "Đã ngắt kết nối RealMiBandTransport.")
    }

    func selectWriteCharacteristic(serviceUUID: String, characteristicUUID: String) {
        let key = "\(serviceUUID)_\(characteristicUUID)"
        guard let characteristic = characteristicsByKey[key] else {
            onLog?(.warn, "Không tìm thấy characteristic \(characteristicUUID) để gắn.")
            return
        }
        writeCharacteristic = characteristic
        activeWriteCharacteristicUUID = characteristic.uuid.uuidString
        customServiceUUIDString = serviceUUID
        customWriteUUIDString = characteristic.uuid.uuidString
        onLog?(.info, "Đã chọn characteristic ghi: \(characteristic.uuid.uuidString) (service \(serviceUUID)).")
    }

    func send(packet: BandNavigationPacket) async throws -> BandSendReceipt {
        guard let peripheral = activePeripheral, state.isConnected else {
            throw BandTransportError.notConnected
        }

        let start = CFAbsoluteTimeGetCurrent()
        let negotiatedMTU = max(23, peripheral.maximumWriteValueLength(for: .withoutResponse))
        self.mtu = negotiatedMTU

        // Path A: Authenticated Xiaomi BLE V2 session -> prefer AppLink/Interconnect (.rpk) when installed, fallback to notification
        if let session = bleV2Session, session.state.isAuthenticated {
            var usedWatchApp = false
            if packet.isNavigating {
                usedWatchApp = session.sendNavigationToWatchApp(
                    packet: packet,
                    autoLaunch: autoOpenWatchAppOnNavigation,
                    displayConfig: displayConfig,
                    forceMap: false
                )
                if !usedWatchApp {
                    session.sendNavigationNotification(packet: packet)
                }
            } else {
                session.resetNavigationLaunchState()
                _ = session.sendNavigationToWatchApp(
                    packet: packet,
                    autoLaunch: false,
                    displayConfig: displayConfig,
                    forceMap: false
                )
            }

            // If user explicitly bound a custom relay characteristic (other than BLE V2 005F), also forward raw mini-map frame
            if let customChar = writeCharacteristic, customChar != miWearTXCharacteristic {
                let frame = packet.encodeBinaryFrame()
                let chunks = BandNavigationPacket.chunkFrame(frame, mtu: negotiatedMTU)
                let writeType: CBCharacteristicWriteType = customChar.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
                for chunk in chunks {
                    peripheral.writeValue(chunk, for: customChar, type: writeType)
                    if writeType == .withoutResponse {
                        try? await Task.sleep(nanoseconds: 8_000_000)
                    }
                }
            }

            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            let summaryBytes = usedWatchApp
                ? (packet.miniMapBytes.count + packet.streetName.utf8.count + 96)
                : (packet.streetName.utf8.count + packet.instruction.utf8.count + 48)
            if packet.isNavigating {
                let modeLabel = usedWatchApp ? "AppLink .rpk" : "BLE V2 Notify"
                onLog?(.ble, "\(modeLabel) TX #\(packet.sequenceNumber): \(packet.direction.shortLabel) • \(NavFormatter.distance(packet.distanceMeters)) (\(packet.miniMapBytes.count) B) (\(NavFormatter.milliseconds(elapsedMs)))")
            }
            return BandSendReceipt(framedBytes: summaryBytes, chunksSent: max(1, (summaryBytes + 779) / 780), elapsedMs: elapsedMs)
        }

        // Path B: Custom Vela Relay characteristic (non-BLE-V2)
        let frame = packet.encodeBinaryFrame()
        let chunks = BandNavigationPacket.chunkFrame(frame, mtu: negotiatedMTU)

        guard let characteristic = writeCharacteristic else {
            onLog?(
                .warn,
                "Chưa gắn characteristic ghi (target: \(customWriteUUIDString)). Mở GATT Explorer trong Cài đặt để chọn UUID ghi thực tế. Frame: \(frame.count) B (\(chunks.count) chunk)."
            )
            throw BandTransportError.characteristicMissing(customWriteUUIDString)
        }

        let writeType: CBCharacteristicWriteType = characteristic.properties.contains(.writeWithoutResponse)
            ? .withoutResponse
            : .withResponse

        for chunk in chunks {
            peripheral.writeValue(chunk, for: characteristic, type: writeType)
            if writeType == .withoutResponse {
                try? await Task.sleep(nanoseconds: 8_000_000)
            }
        }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        onLog?(
            .ble,
            "REAL TX #\(packet.sequenceNumber): \(frame.count) B (\(chunks.count) chunk, MTU \(negotiatedMTU)) → \(characteristic.uuid.uuidString) trong \(NavFormatter.milliseconds(elapsedMs))"
        )

        return BandSendReceipt(
            framedBytes: frame.count,
            chunksSent: chunks.count,
            elapsedMs: elapsedMs
        )
    }

    private func isCandidateName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("band") ||
            lower.contains("xiaomi") ||
            lower.contains("mi ") ||
            lower.contains("xmsh") ||
            lower.contains("smart") ||
            lower.contains("watch") ||
            lower.contains("relay")
    }

    private func isCandidateBand(name: String, advertisementData: [String: Any]) -> Bool {
        if showAllDevices { return true }
        if isCandidateName(name) { return true }
        let customService = customServiceUUIDString.uppercased()
        if let uuids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            for uuid in uuids {
                if uuid == ProprietaryUUIDs.xiaomiWearableService || uuid.uuidString.uppercased() == customService {
                    return true
                }
            }
        }
        return false
    }
}

private extension CBUUID {
    convenience init?(optionalString: String) {
        let trimmed = optionalString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count == 4 || trimmed.count == 8 || trimmed.count == 36 else {
            return nil
        }
        self.init(string: trimmed)
    }
}

// MARK: - CBCentralManagerDelegate

extension RealMiBandTransport: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                self.onLog?(.info, "CoreBluetooth đã sẵn sàng (PoweredOn).")
                if let targetID = self.pendingPeripheralID {
                    self.connectByPeripheralID(targetID)
                } else if self.pendingScan {
                    self.startScan()
                }
            case .poweredOff:
                self.state = .failed(reason: "Bluetooth đang tắt")
                self.onLog?(.warn, "Bluetooth trên iPhone đang tắt.")
            case .unauthorized:
                self.state = .failed(reason: "Chưa cấp quyền Bluetooth")
                self.onLog?(.error, "Ứng dụng chưa được cấp quyền Bluetooth trong Cài đặt iOS.")
            case .unsupported:
                self.state = .failed(reason: "Thiết bị không hỗ trợ BLE")
                self.onLog?(.error, "Thiết bị này không hỗ trợ Bluetooth Low Energy.")
            default:
                self.onLog?(.info, "Trạng thái CoreBluetooth: \(central.state.rawValue)")
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rawName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let localName = rawName.isEmpty ? "BLE (\(peripheral.identifier.uuidString.prefix(6)))" : rawName

        Task { @MainActor in
            if rawName.isEmpty && !self.showAllDevices {
                return
            }
            guard self.isCandidateBand(name: localName, advertisementData: advertisementData) else { return }

            self.peripheralsById[peripheral.identifier] = peripheral
            let info = BandDeviceInfo(
                id: peripheral.identifier,
                name: localName,
                rssi: RSSI.intValue,
                advertisedServiceHint: rawName.isEmpty ? "Ẩn tên (BLE Peripheral)" : "BLE Peripheral",
                isMock: false
            )

            if let existingIndex = self.discoveredDevices.firstIndex(where: { $0.id == info.id }) {
                self.discoveredDevices[existingIndex] = info
            } else {
                self.discoveredDevices.append(info)
                self.onLog?(.info, "Phát hiện BLE: \(localName) (RSSI \(RSSI.intValue) dBm)")
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            let name = peripheral.name ?? "Mi Band 10"
            self.state = .connected(deviceName: name)
            self.onLog?(.info, "CoreBluetooth đã kết nối \(name). Đang khám phá toàn bộ GATT services...")
            // Discover all services so GATT Explorer can inspect every writable characteristic
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            let message = error?.localizedDescription ?? "Không thể kết nối"
            self.state = .failed(reason: message)
            self.onLog?(.error, "Kết nối BLE thất bại: \(message)")
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.bleV2Session?.stopKeepalive()
            self.bleV2Session = nil
            self.miWearRXCharacteristic = nil
            self.miWearTXCharacteristic = nil
            self.writeCharacteristic = nil
            self.activeWriteCharacteristicUUID = nil
            self.activePeripheral = nil
            self.discoveredCharacteristics = []
            self.characteristicsByKey = [:]
            if let error {
                self.state = .failed(reason: error.localizedDescription)
                self.onLog?(.warn, "Mất kết nối BLE: \(error.localizedDescription)")
            } else {
                self.state = .disconnected
                self.onLog?(.info, "Đã ngắt kết nối BLE.")
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension RealMiBandTransport: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            if let error {
                self.onLog?(.error, "Lỗi khám phá service: \(error.localizedDescription)")
                return
            }
            guard let services = peripheral.services, !services.isEmpty else {
                self.onLog?(.warn, "Không tìm thấy service nào trên thiết bị.")
                return
            }
            self.onLog?(.info, "Tìm thấy \(services.count) GATT service(s).")
            for service in services {
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            if let error {
                self.onLog?(.error, "Lỗi khám phá characteristic: \(error.localizedDescription)")
                return
            }
            guard let characteristics = service.characteristics else { return }
            let targetWrite = self.customWriteUUIDString.uppercased()
            let rxCBUUID = CBUUID(string: MiWearBLEV2.rxCharacteristicUUID)
            let txCBUUID = CBUUID(string: MiWearBLEV2.txCharacteristicUUID)

            for characteristic in characteristics {
                let key = "\(service.uuid.uuidString)_\(characteristic.uuid.uuidString)"
                self.characteristicsByKey[key] = characteristic

                let item = DiscoveredGATTCharacteristic(
                    serviceUUID: service.uuid.uuidString,
                    characteristicUUID: characteristic.uuid.uuidString,
                    canWrite: characteristic.properties.contains(.write),
                    canWriteWithoutResponse: characteristic.properties.contains(.writeWithoutResponse),
                    canNotify: characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate)
                )

                if let existingIdx = self.discoveredCharacteristics.firstIndex(where: { $0.id == item.id }) {
                    self.discoveredCharacteristics[existingIdx] = item
                } else {
                    self.discoveredCharacteristics.append(item)
                }

                if characteristic.uuid == rxCBUUID {
                    self.miWearRXCharacteristic = characteristic
                    self.onLog?(.info, "Phát hiện RX_UUID Mi Band 10 (\(characteristic.uuid.uuidString)). Bật Notify...")
                    peripheral.setNotifyValue(true, for: characteristic)
                } else if characteristic.uuid == txCBUUID {
                    self.miWearTXCharacteristic = characteristic
                    self.writeCharacteristic = characteristic
                    self.activeWriteCharacteristicUUID = characteristic.uuid.uuidString
                    self.onLog?(.info, "Phát hiện TX_UUID Mi Band 10 (\(characteristic.uuid.uuidString)) — sẵn sàng ghi BLE V2.")
                } else if characteristic.uuid.uuidString.uppercased() == targetWrite && self.writeCharacteristic == nil {
                    self.writeCharacteristic = characteristic
                    self.activeWriteCharacteristicUUID = characteristic.uuid.uuidString
                    self.onLog?(.info, "Tự động gắn characteristic ghi: \(characteristic.uuid.uuidString)")
                }
            }

            self.maybeStartMiWearV2Handshake(on: peripheral)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            if let error {
                self.onLog?(.error, "Lỗi bật Notify \(characteristic.uuid.uuidString): \(error.localizedDescription)")
                return
            }
            if characteristic.uuid == CBUUID(string: MiWearBLEV2.rxCharacteristicUUID), characteristic.isNotifying {
                self.onLog?(.ble, "Đã bật Notify \(characteristic.uuid.uuidString) thành công!")
                self.maybeStartMiWearV2Handshake(on: peripheral)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        Task { @MainActor in
            if characteristic.uuid == CBUUID(string: MiWearBLEV2.rxCharacteristicUUID) {
                self.bleV2Session?.handleIncomingBytes(value)
            }
        }
    }

    private func maybeStartMiWearV2Handshake(on peripheral: CBPeripheral) {
        guard let rx = miWearRXCharacteristic, rx.isNotifying,
              let tx = miWearTXCharacteristic else {
            return
        }
        guard bleV2Session == nil else { return }

        guard let key16 = authKeyHex.flatMap({ MiWearProtocol.parseAuthKey(hex: $0) }) else {
            onLog?(.warn, "Đã thấy cặp 0000005E/0000005F của Mi Band 10 nhưng chưa có AuthKey 32 hex. Hãy nhập từ thư mục Mi Fitness!")
            return
        }

        let session = MiWearBLEV2Session(authKey16: key16)
        session.onLog = { [weak self] level, msg in
            self?.onLog?(level, msg)
        }
        session.onSendRaw = { [weak self, weak peripheral, weak tx] rawData in
            guard let self, let peripheral, let tx else { return }
            let chunkSize = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
            self.mtu = chunkSize
            var offset = 0
            while offset < rawData.count {
                let end = min(rawData.count, offset + chunkSize)
                self.txSliceQueue.append(rawData.subdata(in: offset..<end))
                offset = end
            }
            self.drainTXQueue(on: peripheral, tx: tx)
        }
        session.onStateChange = { [weak self] v2State in
            guard let self else { return }
            if case .authenticated(let model, let fw) = v2State {
                let label = model ?? (peripheral.name ?? "Mi Band 10")
                let suffix = fw != nil ? " (FW \(fw!))" : ""
                self.state = .connected(deviceName: "\(label)\(suffix)")
            }
        }
        session.onRpkListReceived = { [weak self] apps in
            self?.onRpkListChange?(apps)
        }
        session.onRpkInstallProgress = { [weak self] status in
            self?.onRpkInstallProgress?(status)
        }
        session.onWatchAppBecameOnline = { [weak self] pkg in
            self?.onWatchAppBecameOnline?(pkg)
        }

        self.bleV2Session = session
        session.startSession()
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor in
            guard let tx = self.miWearTXCharacteristic else { return }
            self.drainTXQueue(on: peripheral, tx: tx)
        }
    }

    private func drainTXQueue(on peripheral: CBPeripheral, tx: CBCharacteristic) {
        while !txSliceQueue.isEmpty && peripheral.canSendWriteWithoutResponse {
            let slice = txSliceQueue.removeFirst()
            peripheral.writeValue(slice, for: tx, type: .withoutResponse)
        }
    }

    func requestRpkList() {
        guard let session = bleV2Session, session.state.isAuthenticated else {
            onLog?(.warn, "Cần kết nối và xác thực BLE V2 xong trước khi đọc danh sách .rpk.")
            return
        }
        session.requestRpkList()
    }

    func runWatchfaceAndRpkProbe() {
        guard let session = bleV2Session, session.state.isAuthenticated else {
            onLog?(.warn, "Cần kết nối và xác thực BLE V2 xong trước khi dò Watchface & RPK.")
            return
        }
        session.runWatchfaceAndRpkProbe()
    }

    func sendTestBLEV2Notification() {
        guard let session = bleV2Session, session.state.isAuthenticated else {
            onLog?(.warn, "BLE V2 chưa xác thực nên chỉ gửi qua Thông báo iOS (ANCS).")
            return
        }
        let sample = BandNavigationPacket(
            sequenceNumber: 99,
            direction: .right,
            distanceMeters: 250,
            streetName: "Đường Nguyễn Huệ",
            instruction: "Rẽ phải vào Đường Nguyễn Huệ",
            heading: 90,
            speedKmh: 30,
            isNavigating: true,
            timestamp: Date(),
            miniMapBytes: Data()
        )
        session.sendNavigationNotification(packet: sample)
        onLog?(.ble, "BLE V2 TX test notification: Rẽ phải • 250 m → Band 10.")
    }

    func installRpk(appId: String, rpkData: Data) {
        guard let session = bleV2Session, session.state.isAuthenticated else {
            onRpkInstallProgress?("Chưa xác thực BLE V2 với Mi Band 10.")
            return
        }
        session.startRpkInstall(appId: appId, rpkData: rpkData)
    }

    func launchWatchApp(packageName: String = MiWearProtocol.watchAppPackage) {
        guard let session = bleV2Session, session.state.isAuthenticated else {
            onLog?(.warn, "Cần kết nối và xác thực BLE V2 xong trước khi mở \(packageName).")
            return
        }
        session.launchRpkApp(packageName: packageName)
    }

    func sendDisplayConfig(_ config: BandDisplayConfig) {
        self.displayConfig = config
        bleV2Session?.sendWatchDisplayConfig(config)
    }

    func sendForceMapPacket(_ packet: BandNavigationPacket, autoLaunch: Bool = true) {
        guard let session = bleV2Session, session.state.isAuthenticated else { return }
        _ = session.sendNavigationToWatchApp(
            packet: packet,
            autoLaunch: autoLaunch,
            displayConfig: displayConfig,
            forceMap: true
        )
    }
}
