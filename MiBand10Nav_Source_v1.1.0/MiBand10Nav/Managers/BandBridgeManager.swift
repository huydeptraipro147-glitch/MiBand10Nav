import Foundation
import UIKit
import CoreLocation
import Combine

/// Orchestrates BLE transport selection (Mock vs Real), scanning, connection lifecycle,
/// mini-map rendering throttling, binary packet framing, and telemetry/logging.
@MainActor
final class BandBridgeManager: ObservableObject {
    // MARK: - Published UI State

    @Published var transportMode: TransportMode = .mock {
        didSet {
            guard oldValue != transportMode else { return }
            switchTransport(to: transportMode)
        }
    }

    @Published private(set) var connectionState: BandConnectionState = .disconnected
    @Published private(set) var discoveredDevices: [BandDeviceInfo] = []
    @Published private(set) var discoveredCharacteristics: [DiscoveredGATTCharacteristic] = []
    @Published private(set) var activeWriteCharacteristicUUID: String?
    @Published private(set) var latestPacket: BandNavigationPacket = .sampleIdle
    @Published private(set) var latestMiniMapImage: UIImage?
    @Published private(set) var telemetry = TelemetryStats()
    @Published private(set) var logs: [LogEntry] = []

    // Editable UUIDs for RealMiBandTransport / Vela relay bridge
    @Published var customServiceUUID: String = RealMiBandTransport.ProprietaryUUIDs.defaultRelayService {
        didSet { realTransport.customServiceUUIDString = customServiceUUID }
    }
    @Published var customWriteUUID: String = RealMiBandTransport.ProprietaryUUIDs.defaultRelayWrite {
        didSet { realTransport.customWriteUUIDString = customWriteUUID }
    }
    @Published var showAllBLEDevices: Bool = false {
        didSet { realTransport.showAllDevices = showAllBLEDevices }
    }
    @Published var importedProfile: MiFitnessDeviceProfile?
    @Published var importedDevices: [MiFitnessDevice] = []
    @Published var showingImportedDevicePicker: Bool = false
    @Published var lastImportMessage: String?
    @Published private(set) var installedRpks: [XiaomiRpkAppInfo] = []
    @Published var rpkInstallStatus: String = "Chưa nạp .rpk"

    private static let importedProfileDefaultsKey = "miband10nav.importedMiFitnessProfile"
    private static let displayConfigDefaultsKey = "miband10nav.bandDisplayConfig.v4"

    // User-configurable settings
    @Published var displayConfig: BandDisplayConfig = BandDisplayConfig() {
        didSet {
            saveDisplayConfig()
            realTransport.sendDisplayConfig(displayConfig)
            if oldValue.mapTheme != displayConfig.mapTheme ||
                oldValue.showMapBackground != displayConfig.showMapBackground ||
                abs(oldValue.zoomMeters - displayConfig.zoomMeters) >= 15 {
                refreshLatestRender(pushToBand: true, forceNavigating: latestPacket.isNavigating, forceMapSend: true)
            }
        }
    }
    @Published var lastDisplayApplyFeedback: String?
    @Published var updateIntervalSeconds: Double = 1.0
    @Published var mapQuality: MapQualityPreset = .balanced
    @Published var autoReconnect: Bool = true
    @Published var significantDistanceDeltaMeters: Int = 12
    @Published var mirrorViaSystemNotifications: Bool = true {
        didSet {
            if mirrorViaSystemNotifications {
                localNotificationRelay.requestPermissionIfNeeded()
            }
        }
    }
    @Published var autoOpenWatchAppOnNavigation: Bool = true {
        didSet { realTransport.autoOpenWatchAppOnNavigation = autoOpenWatchAppOnNavigation }
    }

    // MARK: - Private Dependencies

    private var transport: BandTransport
    private let mockTransport = MockBandTransport()
    private let realTransport = RealMiBandTransport()
    private let miniMapRenderer = MiniMapRenderer()
    private let localNotificationRelay = LocalNotificationRelay()
    let remoteLogger = RemoteDebugLogger()

    private var sequenceNumber: UInt16 = 0
    private var lastSentAt: Date = .distantPast
    private var lastSentDistance: Int = -1
    private var lastSentDirection: TurnDirection?
    private var lastConnectedDevice: BandDeviceInfo?
    private var latestCoordinate = CLLocationCoordinate2D(latitude: 10.7745, longitude: 106.7019)
    private var latestRouteCoordinates: [CLLocationCoordinate2D] = []
    private var isSending = false
    private let maxLogEntries = 80

    init() {
        self.transport = mockTransport
        self.customServiceUUID = realTransport.customServiceUUIDString
        self.customWriteUUID = realTransport.customWriteUUIDString
        loadDisplayConfig()
        realTransport.displayConfig = displayConfig
        localNotificationRelay.onLog = { [weak self] level, msg in
            self?.appendLog(level, msg)
        }
        if mirrorViaSystemNotifications {
            localNotificationRelay.requestPermissionIfNeeded()
        }
        loadSavedProfile()
        wireTransportCallbacks(mockTransport)
        wireTransportCallbacks(realTransport)

        appendLog(.info, "Khởi tạo BandBridgeManager ở chế độ \(transportMode.shortName).")

        // Auto-connect to Mock Mi Band 10 so UI preview & telemetry are live immediately
        Task { @MainActor in
            self.connect(to: MockBandTransport.defaultMockDevice)
        }
    }

    func selectWriteCharacteristic(_ item: DiscoveredGATTCharacteristic) {
        realTransport.selectWriteCharacteristic(
            serviceUUID: item.serviceUUID,
            characteristicUUID: item.characteristicUUID
        )
        customServiceUUID = item.serviceUUID
        customWriteUUID = item.characteristicUUID
    }

    // MARK: - Mi Fitness Folder / File Import

    func importMiFitnessURL(_ url: URL) {
        let report = MiFitnessProfileImporter.importWithReport(from: url)
        guard !report.devices.isEmpty else {
            let sample = report.sampleFiles.isEmpty ? "trống" : report.sampleFiles.joined(separator: ", ")
            lastImportMessage = "Đã quét \(report.filesScanned) file trong \(url.lastPathComponent) nhưng chưa thấy thiết bị Mi Fitness (MHWCahe). File mẫu: \(sample)"
            appendLog(.warn, "Quét \(report.filesScanned) file (\(sample)) không thấy thiết bị trong MHWCahe.")
            return
        }

        importedDevices = report.devices
        if report.devices.count == 1, let single = report.devices.first {
            selectImportedDevice(single)
        } else {
            lastImportMessage = "Tìm thấy \(report.devices.count) thiết bị trong \(url.lastPathComponent). Hãy chọn thiết bị."
            appendLog(.info, "Tìm thấy \(report.devices.count) thiết bị Mi Fitness trong \(url.lastPathComponent).")
            showingImportedDevicePicker = true
        }
    }

    func selectImportedDevice(_ device: MiFitnessDevice) {
        let displayName = device.model.isEmpty ? device.name : "\(device.name) (\(device.model))"
        let profile = MiFitnessDeviceProfile(
            name: displayName,
            macAddress: device.mac,
            authKeyHex: device.encryptKey ?? "",
            peripheralIDString: device.peripheralID?.uuidString,
            sourceFileName: "MHWCahe (\(device.region.isEmpty ? "yycache" : device.region))",
            importedAt: Date()
        )
        saveProfile(profile)

        let keyNote = device.encryptKey != nil ? "Có AuthKey 16 byte" : "Không có AuthKey"
        lastImportMessage = "Đã chọn \(displayName) • \(keyNote)."
        appendLog(.info, "Đã nạp \(displayName) • MAC \(device.mac.isEmpty ? "—" : device.mac) • Key \(profile.maskedAuthKey).")

        if transportMode != .real {
            transportMode = .real
        }
        if let uuid = device.peripheralID {
            realTransport.connectByPeripheralID(uuid)
        } else {
            startScan()
        }
    }

    func connectToSavedPeripheralID() {
        guard let uuid = importedProfile?.peripheralUUID else { return }
        if transportMode != .real {
            transportMode = .real
        }
        realTransport.connectByPeripheralID(uuid)
    }

    func sendTestNotificationToBand() {
        localNotificationRelay.sendTestNotificationNow()
        if transportMode == .real {
            realTransport.sendTestBLEV2Notification()
        }
    }

    // MARK: - RPK List & Install (BLE V2)

    func requestBandRpkList() {
        realTransport.requestRpkList()
    }

    func runWatchfaceAndRpkProbe() {
        realTransport.runWatchfaceAndRpkProbe()
    }

    func launchBandWatchApp() {
        realTransport.launchWatchApp(packageName: MiWearProtocol.watchAppPackage)
    }

    static let bundledRpkVersionCode: Int = 11

    var hasBundledRpk: Bool {
        Bundle.main.url(forResource: "MiBand10NavWatch", withExtension: "rpk") != nil
    }

    func installBundledRpk() {
        guard let url = Bundle.main.url(forResource: "MiBand10NavWatch", withExtension: "rpk") else {
            rpkInstallStatus = "Không tìm thấy MiBand10NavWatch.rpk trong gói ứng dụng."
            appendLog(.error, rpkInstallStatus)
            return
        }
        do {
            let data = try Data(contentsOf: url)
            let appId = MiWearProtocol.watchAppPackage
            appendLog(.info, "Nạp .rpk tích hợp sẵn v1.1.0 (\(data.count) B) -> \(appId)...")
            realTransport.installRpk(appId: appId, rpkData: data)
        } catch {
            rpkInstallStatus = "Lỗi đọc .rpk tích hợp sẵn: \(error.localizedDescription)"
            appendLog(.error, rpkInstallStatus)
        }
    }

    func installRpkFile(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: url)
            let rawStem = url.deletingPathExtension().lastPathComponent
            let appId = Self.normalizeRpkPackageId(rawStem)
            appendLog(.info, "Chuẩn bị nạp .rpk: file=\(url.lastPathComponent) -> package=\(appId) (\(data.count) B)")
            realTransport.installRpk(appId: appId, rpkData: data)
        } catch {
            rpkInstallStatus = "Lỗi đọc file .rpk: \(error.localizedDescription)"
            appendLog(.error, rpkInstallStatus)
        }
    }

    private static func normalizeRpkPackageId(_ filenameStem: String) -> String {
        let trimmed = filenameStem.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip aiot-toolkit build suffix: ".debug.1.0.0" / ".release.1.0.0" / ".debug"
        if let range = trimmed.range(of: #"\.(debug|release)(\.\d+)*$"#, options: [.regularExpression, .caseInsensitive]) {
            let stripped = String(trimmed[..<range.lowerBound])
            if !stripped.isEmpty {
                return stripped
            }
        }
        return trimmed
    }

    func saveManualProfile(name: String, mac: String, authKey: String) {
        let profile = MiFitnessDeviceProfile(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Mi Band 10" : name.trimmingCharacters(in: .whitespacesAndNewlines),
            macAddress: mac.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            authKeyHex: authKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            sourceFileName: "Nhập thủ công",
            importedAt: Date()
        )
        saveProfile(profile)
        let keyStatus = MiWearProtocol.parseAuthKey(hex: profile.authKeyHex) != nil
            ? "auth_key 16 byte hợp lệ"
            : "chưa có auth_key 32 hex"
        lastImportMessage = "Đã lưu hồ sơ \(profile.name) (\(keyStatus))."
        appendLog(.info, "Đã lưu hồ sơ thủ công: \(profile.name) • \(keyStatus) • target \(MiWearProtocol.watchAppPackage).")
    }

    func clearImportedProfile() {
        importedProfile = nil
        lastImportMessage = nil
        UserDefaults.standard.removeObject(forKey: Self.importedProfileDefaultsKey)
        appendLog(.info, "Đã xóa hồ sơ Mi Fitness đã nhập.")
    }

    private func saveProfile(_ profile: MiFitnessDeviceProfile) {
        importedProfile = profile
        realTransport.authKeyHex = profile.authKeyHex
        if let data = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(data, forKey: Self.importedProfileDefaultsKey)
        }
    }

    private func loadSavedProfile() {
        guard let data = UserDefaults.standard.data(forKey: Self.importedProfileDefaultsKey),
              let profile = try? JSONDecoder().decode(MiFitnessDeviceProfile.self, from: data) else {
            return
        }
        importedProfile = profile
        realTransport.authKeyHex = profile.authKeyHex
    }

    // MARK: - Transport Switching

    private func switchTransport(to mode: TransportMode) {
        transport.disconnect()
        lastConnectedDevice = nil
        transport = (mode == .mock) ? mockTransport : realTransport
        discoveredDevices = transport.discoveredDevices
        connectionState = transport.state
        appendLog(.info, "Đã chuyển transport sang \(mode.displayName).")

        if mode == .mock {
            connect(to: MockBandTransport.defaultMockDevice)
        } else if let savedUUID = importedProfile?.peripheralUUID {
            realTransport.connectByPeripheralID(savedUUID)
        }
    }

    private func wireTransportCallbacks(_ target: BandTransport) {
        target.onStateChange = { [weak self, weak target] newState in
            guard let self, let target, self.transport === target else { return }
            self.connectionState = newState
            if case .failed = newState, self.autoReconnect {
                if self.transportMode == .mock, let device = self.lastConnectedDevice, device.isMock {
                    self.scheduleReconnect(to: device)
                } else if self.transportMode == .real, let targetID = self.realTransport.lastTargetPeripheralID ?? self.importedProfile?.peripheralUUID {
                    self.scheduleRealReconnect(to: targetID)
                }
            }
        }

        target.onDevicesChange = { [weak self, weak target] devices in
            guard let self, let target, self.transport === target else { return }
            self.discoveredDevices = devices
        }

        target.onLog = { [weak self] level, message in
            self?.appendLog(level, message)
        }

        if let real = target as? RealMiBandTransport {
            real.onCharacteristicsChange = { [weak self] chars in
                self?.discoveredCharacteristics = chars
            }
            real.onActiveCharacteristicChange = { [weak self] uuid in
                self?.activeWriteCharacteristicUUID = uuid
            }
            real.onRpkListChange = { [weak self] apps in
                self?.installedRpks = apps
            }
            real.onRpkInstallProgress = { [weak self] status in
                self?.rpkInstallStatus = status
            }
            real.onWatchAppBecameOnline = { [weak self] pkg in
                guard let self, pkg == MiWearProtocol.watchAppPackage, self.connectionState.isConnected else { return }
                Task { @MainActor in
                    self.realTransport.sendDisplayConfig(self.displayConfig)
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    self.realTransport.sendForceMapPacket(self.latestPacket)
                }
            }
        }
    }

    // MARK: - Connection Controls

    func startScan() {
        transport.startScan()
    }

    func stopScan() {
        transport.stopScan()
    }

    func connect(to device: BandDeviceInfo) {
        lastConnectedDevice = device
        transport.connect(to: device)
    }

    func disconnect() {
        lastConnectedDevice = nil
        transport.disconnect()
    }

    func toggleQuickConnect() {
        if connectionState.isConnected {
            disconnect()
        } else if transportMode == .mock {
            connect(to: MockBandTransport.defaultMockDevice)
        } else {
            startScan()
        }
    }

    private func scheduleReconnect(to device: BandDeviceInfo) {
        connectionState = .reconnecting(deviceName: device.name, attempt: 1)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard self.autoReconnect, !self.connectionState.isConnected else { return }
            self.connect(to: device)
        }
    }

    private func scheduleRealReconnect(to peripheralID: UUID) {
        connectionState = .reconnecting(deviceName: importedProfile?.name ?? "Mi Band 10", attempt: 1)
        appendLog(.ble, "Đang tự động kết nối lại BLE V2 sau 1.5 giây...")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard self.autoReconnect, self.transportMode == .real, !self.connectionState.isConnected else { return }
            self.realTransport.connectByPeripheralID(peripheralID)
        }
    }

    // MARK: - Throttled Navigation Mirroring

    func pushNavigationUpdate(
        coordinate: CLLocationCoordinate2D,
        heading: Double,
        speedKmh: Double,
        direction: TurnDirection,
        distanceMeters: Int,
        streetName: String,
        instruction: String,
        routeCoordinates: [CLLocationCoordinate2D],
        isNavigating: Bool,
        force: Bool = false,
        forceMapSend: Bool = false
    ) {
        let now = Date()
        let timeElapsed = now.timeIntervalSince(lastSentAt)
        let directionChanged = (lastSentDirection != direction)
        let distanceChanged = abs(distanceMeters - lastSentDistance) >= significantDistanceDeltaMeters

        if !force && !forceMapSend {
            guard timeElapsed >= updateIntervalSeconds || directionChanged || distanceChanged else {
                return
            }
        }

        if !force && !forceMapSend && isSending { return }
        isSending = true
        lastSentAt = now
        lastSentDistance = distanceMeters
        lastSentDirection = direction
        latestCoordinate = coordinate
        if !routeCoordinates.isEmpty {
            latestRouteCoordinates = routeCoordinates
        }

        let effectiveRoute = latestRouteCoordinates.isEmpty ? routeCoordinates : latestRouteCoordinates

        Task { @MainActor in
            defer { self.isSending = false }

            // 1. Render crisp 1:1 Route-Only OLED PNG (~1.2–2.2 KB) at exact live position
            let renderResult = await self.miniMapRenderer.renderMiniMap(
                userCoordinate: coordinate,
                heading: heading,
                routeCoordinates: effectiveRoute,
                direction: direction,
                quality: self.mapQuality,
                useMapKitBackground: self.displayConfig.showMapBackground,
                theme: self.displayConfig.mapTheme,
                zoomMeters: self.displayConfig.zoomMeters,
                isNavigating: isNavigating
            )
            self.latestMiniMapImage = renderResult.image

            // 2. Frame packet with strictly increasing sequenceNumber so Band never reverts to an older frame
            self.sequenceNumber &+= 1
            let packet = BandNavigationPacket(
                sequenceNumber: self.sequenceNumber,
                direction: direction,
                distanceMeters: distanceMeters,
                streetName: streetName,
                instruction: instruction,
                heading: heading,
                speedKmh: speedKmh,
                isNavigating: isNavigating,
                timestamp: now,
                miniMapBytes: renderResult.jpegData
            )
            self.latestPacket = packet

            // 3. Send via active transport (if connected)
            var framedBytes = renderResult.jpegData.count
            var chunksSent = max(1, (renderResult.jpegData.count + 779) / 780)
            var sendElapsedMs: Double = 0
            var lastError: String?

            if self.connectionState.isConnected {
                do {
                    if forceMapSend, self.transportMode == .real {
                        self.realTransport.sendForceMapPacket(packet, autoLaunch: true)
                        self.lastDisplayApplyFeedback = "Đã gửi tuyến đường (\(self.displayConfig.layout.displayName), \(renderResult.jpegData.count) B) lên Band 10!"
                    } else {
                        let receipt = try await self.transport.send(packet: packet)
                        framedBytes = receipt.framedBytes
                        chunksSent = receipt.chunksSent
                        sendElapsedMs = receipt.elapsedMs
                    }
                } catch {
                    lastError = error.localizedDescription
                }
            } else {
                lastError = "Chưa kết nối thiết bị"
            }

            let usingWatchApp = (self.transportMode == .real && self.realTransport.isWatchAppReady)
            if directionChanged || force {
                localNotificationRelay.relayIfNeeded(
                    packet: packet,
                    enabled: self.mirrorViaSystemNotifications && !usingWatchApp
                )
            }

            // 4. Update telemetry readout
            self.telemetry = TelemetryStats(
                direction: direction,
                distanceMeters: distanceMeters,
                timestamp: now,
                mapPayloadBytes: renderResult.jpegData.count,
                framedPacketBytes: framedBytes,
                renderTimeMs: renderResult.renderTimeMs,
                bleSendTimeMs: sendElapsedMs,
                chunksSent: chunksSent,
                totalPacketsSent: self.telemetry.totalPacketsSent + (lastError == nil ? 1 : 0),
                lastError: lastError
            )
        }
    }

    func sendTestPacket() {
        let base = CLLocationCoordinate2D(latitude: 10.7745, longitude: 106.7019)
        let previewRoute: [CLLocationCoordinate2D] = [
            CLLocationCoordinate2D(latitude: base.latitude - 0.0014, longitude: base.longitude - 0.0005),
            base,
            CLLocationCoordinate2D(latitude: base.latitude + 0.0013, longitude: base.longitude + 0.0006),
            CLLocationCoordinate2D(latitude: base.latitude + 0.0018, longitude: base.longitude - 0.0012)
        ]
        pushNavigationUpdate(
            coordinate: base,
            heading: 24,
            speedKmh: 34,
            direction: .left,
            distanceMeters: 150,
            streetName: "Đường Nguyễn Huệ",
            instruction: "Rẽ trái vào Đường Nguyễn Huệ",
            routeCoordinates: previewRoute,
            isNavigating: true,
            force: true
        )
    }

    func applyDisplayConfigToBand() {
        guard transportMode == .real, connectionState.isConnected else {
            lastDisplayApplyFeedback = "Đang ở \(transportMode.shortName) (chưa nối BLE thật tới Mi Band 10)."
            appendLog(.warn, "Áp dụng giao diện: chưa nối BLE thật tới Band 10.")
            refreshLatestRender(pushToBand: false, forceNavigating: true)
            return
        }
        lastDisplayApplyFeedback = "Đang mở MiBand10Nav và đẩy giao diện + bản đồ mới lên Band 10..."
        realTransport.sendDisplayConfig(displayConfig)
        refreshLatestRender(pushToBand: true, forceNavigating: true, forceMapSend: true)
    }

    func switchToRealAndConnectSavedBand() {
        if transportMode != .real {
            transportMode = .real
        }
        if let uuid = importedProfile?.peripheralUUID {
            realTransport.connectByPeripheralID(uuid)
        } else {
            realTransport.startScan()
        }
    }

    private func refreshLatestRender(pushToBand: Bool, forceNavigating: Bool, forceMapSend: Bool = false) {
        let route = latestRouteCoordinates.isEmpty ? [
            CLLocationCoordinate2D(latitude: latestCoordinate.latitude - 0.0014, longitude: latestCoordinate.longitude - 0.0005),
            latestCoordinate,
            CLLocationCoordinate2D(latitude: latestCoordinate.latitude + 0.0013, longitude: latestCoordinate.longitude + 0.0006),
            CLLocationCoordinate2D(latitude: latestCoordinate.latitude + 0.0018, longitude: latestCoordinate.longitude - 0.0012)
        ] : latestRouteCoordinates

        pushNavigationUpdate(
            coordinate: latestCoordinate,
            heading: latestPacket.heading,
            speedKmh: max(latestPacket.speedKmh, 34),
            direction: latestPacket.direction,
            distanceMeters: latestPacket.distanceMeters,
            streetName: latestPacket.streetName,
            instruction: latestPacket.instruction,
            routeCoordinates: route,
            isNavigating: forceNavigating || latestPacket.isNavigating,
            force: pushToBand,
            forceMapSend: forceMapSend
        )
    }

    private func saveDisplayConfig() {
        if let data = try? JSONEncoder().encode(displayConfig) {
            UserDefaults.standard.set(data, forKey: Self.displayConfigDefaultsKey)
        }
    }

    private func loadDisplayConfig() {
        if let data = UserDefaults.standard.data(forKey: Self.displayConfigDefaultsKey),
           let cfg = try? JSONDecoder().decode(BandDisplayConfig.self, from: data) {
            displayConfig = cfg
        }
    }

    // MARK: - Logging

    func appendLog(_ level: LogEntry.Level, _ message: String) {
        let entry = LogEntry(timestamp: Date(), level: level, message: message)
        logs.insert(entry, at: 0)
        if logs.count > maxLogEntries {
            logs.removeLast(logs.count - maxLogEntries)
        }
        let deviceLabel = importedProfile?.name ?? transportMode.shortName
        remoteLogger.send(entry: entry, deviceLabel: deviceLabel)
    }

    func sendAllLogsToPC() {
        let deviceLabel = importedProfile?.name ?? transportMode.shortName
        remoteLogger.sendSnapshot(
            entries: logs,
            deviceLabel: deviceLabel,
            statusBadge: connectionState.badgeText
        )
    }

    func formattedLogsText() -> String {
        logs.reversed().map { "[\($0.formattedTime)] [\($0.level.rawValue)] \($0.message)" }.joined(separator: "\n")
    }

    func clearLogs() {
        logs.removeAll()
        appendLog(.info, "Đã xóa nhật ký gói tin.")
    }
}
