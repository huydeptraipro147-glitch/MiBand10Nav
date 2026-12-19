import SwiftUI
import UniformTypeIdentifiers

struct SettingsTabView: View {
    @EnvironmentObject private var bandBridge: BandBridgeManager
    @Environment(\.openURL) private var openURL

    @State private var showingImporter = false
    @State private var showingFileImporter = false
    @State private var showingRpkImporter = false
    @State private var showingXiaomiLogin = false
    @State private var manualName = "Mi Band 10"
    @State private var manualMac = ""
    @State private var manualAuthKey = ""

    private let accentEmerald = Color(red: 0.14, green: 0.78, blue: 0.42)
    private let accentBlue = Color(red: 0.24, green: 0.68, blue: 1.0)

    var body: some View {
        NavigationStack {
            Form {
                // 1. Kết nối Mi Band 10 (BLE V2)
                Section {
                    Picker("Chế độ", selection: $bandBridge.transportMode) {
                        ForEach(TransportMode.allCases) { mode in
                            Text(mode.shortName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text("Trạng thái")
                        Spacer()
                        StatusBadgeView(state: bandBridge.connectionState, mode: bandBridge.transportMode)
                    }

                    if let profile = bandBridge.importedProfile {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(profile.name, systemImage: "applewatch.radiowaves.left.and.right")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(accentEmerald)
                                Spacer()
                                Button("Xóa") {
                                    bandBridge.clearImportedProfile()
                                }
                                .font(.caption)
                                .foregroundStyle(.red)
                            }
                            Text("MAC: \(profile.macAddress.isEmpty ? "-" : profile.macAddress) • Key: \(profile.maskedAuthKey)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)

                            HStack(spacing: 10) {
                                Button {
                                    bandBridge.switchToRealAndConnectSavedBand()
                                } label: {
                                    Label("Kết nối nhanh Band 10", systemImage: "bolt.horizontal.fill")
                                        .font(.caption.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(accentBlue)

                                if bandBridge.connectionState.isConnected {
                                    Button(role: .destructive) {
                                        bandBridge.disconnect()
                                    } label: {
                                        Text("Ngắt")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                    } else {
                        HStack(spacing: 10) {
                            Button {
                                bandBridge.startScan()
                            } label: {
                                Label("Quét BLE", systemImage: "dot.radiowaves.left.and.right")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(accentEmerald)

                            if bandBridge.connectionState.isConnected {
                                Button(role: .destructive) {
                                    bandBridge.disconnect()
                                } label: {
                                    Text("Ngắt kết nối")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    if !bandBridge.discoveredDevices.isEmpty {
                        ForEach(bandBridge.discoveredDevices) { device in
                            Button {
                                bandBridge.connect(to: device)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(device.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(device.advertisedServiceHint)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(device.rssi) dBm")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    DisclosureGroup("Nhập Auth Key từ Mi Fitness / Thủ công") {
                        if let msg = bandBridge.lastImportMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            Button {
                                showingImporter = true
                            } label: {
                                Label("Thư mục Mi Fit", systemImage: "folder.badge.plus")
                            }
                            .buttonStyle(.bordered)

                            Button {
                                showingFileImporter = true
                            } label: {
                                Label("File lẻ", systemImage: "doc.badge.plus")
                            }
                            .buttonStyle(.bordered)

                            Button {
                                openMiFitnessApp()
                            } label: {
                                Label("Mi Fit", systemImage: "arrow.up.forward.app")
                            }
                            .buttonStyle(.bordered)
                        }

                        Button {
                            showingXiaomiLogin = true
                        } label: {
                            Label("Đăng nhập Xiaomi lấy Auth Key", systemImage: "key.fill")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accentEmerald)

                        TextField("Tên thiết bị", text: $manualName)
                        TextField("MAC (AA:BB:CC:DD:EE:FF)", text: $manualMac)
                            .font(.caption.monospaced())
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        TextField("Auth Key (32 hex)", text: $manualAuthKey)
                            .font(.caption.monospaced())
                            .autocorrectionDisabled()
                        Button("Lưu hồ sơ thủ công") {
                            bandBridge.saveManualProfile(
                                name: manualName,
                                mac: manualMac,
                                authKey: manualAuthKey
                            )
                        }
                    }
                    .font(.caption)

                    Toggle("Tự động kết nối lại", isOn: $bandBridge.autoReconnect)
                } header: {
                    Text("Kết nối Mi Band 10 (BLE V2)")
                }

                // 2. Phát triển & Quản lý RPK (Trọng tâm)
                Section {
                    if bandBridge.hasBundledRpk {
                        Button {
                            bandBridge.installBundledRpk()
                        } label: {
                            Label("Cập nhật .rpk v1.1.0 tích hợp sẵn (1 chạm)", systemImage: "arrow.down.circle.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accentEmerald)
                    }

                    HStack(spacing: 10) {
                        Button {
                            showingRpkImporter = true
                        } label: {
                            Label("Nạp file .rpk khác...", systemImage: "square.and.arrow.down.on.square")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            bandBridge.requestBandRpkList()
                        } label: {
                            Label("Kiểm tra .rpk", systemImage: "list.bullet.rectangle")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    HStack(spacing: 10) {
                        Button {
                            bandBridge.launchBandWatchApp()
                        } label: {
                            Label("Mở app Band", systemImage: "play.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accentBlue)

                        Button {
                            bandBridge.sendTestPacket()
                        } label: {
                            Label("Đẩy thử Map", systemImage: "map.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    Text("Trạng thái RPK: \(bandBridge.rpkInstallStatus)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !bandBridge.installedRpks.isEmpty {
                        ForEach(bandBridge.installedRpks) { app in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Image(systemName: app.id == MiWearProtocol.watchAppPackage ? "checkmark.seal.fill" : "app.fill")
                                        .foregroundStyle(app.id == MiWearProtocol.watchAppPackage ? accentEmerald : .secondary)
                                        .font(.caption)
                                    Text(app.name)
                                        .font(.caption.weight(.semibold))
                                    Spacer()
                                    Text("\(app.id) v\(app.versionCode)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                if app.id == MiWearProtocol.watchAppPackage && app.versionCode < BandBridgeManager.bundledRpkVersionCode {
                                    Text("Band đang chạy bản cũ (code \(app.versionCode)). Hãy bấm nút Cập nhật .rpk v1.1.0 ở trên!")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                    }

                    Toggle("Tự mở app .rpk khi bắt đầu dẫn đường", isOn: $bandBridge.autoOpenWatchAppOnNavigation)
                    Toggle("Dự phòng Thông báo iOS (ANCS)", isOn: $bandBridge.mirrorViaSystemNotifications)
                } header: {
                    Text("WatchApp .rpk & Interconnect")
                } footer: {
                    Text("Khi .rpk đã cài và đồng bộ fingerprint (20/0 -> 20/7), app iPhone tự mở MiBand10Nav trên vòng (20/4) và đẩy JSON/PNG (20/8) đồng thời tạm ẩn thông báo ANCS để không che bản đồ.")
                }

                // 3. Tối ưu truyền ảnh Mini-Map & Độ ổn định
                Section {
                    Picker("Chất lượng ảnh PNG", selection: $bandBridge.mapQuality) {
                        ForEach(MapQualityPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Chu kỳ cập nhật ảnh tuyến")
                            Spacer()
                            Text(String(format: "%.2f giây", bandBridge.updateIntervalSeconds))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $bandBridge.updateIntervalSeconds, in: 0.50...3.0, step: 0.25)
                    }

                    Stepper(
                        "Ngưỡng đổi khoảng cách: \(bandBridge.significantDistanceDeltaMeters) m",
                        value: $bandBridge.significantDistanceDeltaMeters,
                        in: 5...50,
                        step: 5
                    )

                    Toggle("Hiện nền MapKit (tắt = Tuyến đường thuần)", isOn: $bandBridge.displayConfig.showMapBackground)
                } header: {
                    Text("Ổn định Mini-Map PNG")
                }

                // 4. Công cụ Debug RPK / GATT / PC (Gọn trong nhóm thu gọn)
                Section {
                    DisclosureGroup("GATT Explorer, Dò Watchface & Log PC") {
                        Toggle("Hiện mọi thiết bị BLE (kể cả ẩn tên)", isOn: $bandBridge.showAllBLEDevices)

                        Button {
                            bandBridge.runWatchfaceAndRpkProbe()
                        } label: {
                            Label("Dò kênh Watchface (4) & RPK (20)", systemImage: "waveform.path.ecg")
                        }

                        Button {
                            bandBridge.sendTestNotificationToBand()
                        } label: {
                            Label("Thử thông báo type=7 / ANCS", systemImage: "bell.badge")
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Custom Relay Service / Write UUID")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            TextField("Service UUID", text: $bandBridge.customServiceUUID)
                                .font(.caption.monospaced())
                                .textInputAutocapitalization(.characters)
                            TextField("Write UUID", text: $bandBridge.customWriteUUID)
                                .font(.caption.monospaced())
                                .textInputAutocapitalization(.characters)
                        }

                        if !bandBridge.discoveredCharacteristics.isEmpty {
                            ForEach(bandBridge.discoveredCharacteristics) { item in
                                Button {
                                    if item.isWritable {
                                        bandBridge.selectWriteCharacteristic(item)
                                    }
                                } label: {
                                    HStack {
                                        Text("\(item.characteristicUUID) (\(item.propertiesSummary))")
                                            .font(.system(size: 10, design: .monospaced))
                                            .lineLimit(1)
                                        Spacer()
                                        if bandBridge.activeWriteCharacteristicUUID?.uppercased() == item.characteristicUUID.uppercased() {
                                            Image(systemName: "checkmark.seal.fill")
                                                .foregroundStyle(accentEmerald)
                                        }
                                    }
                                }
                                .disabled(!item.isWritable)
                            }
                        }

                        RemoteDebugInlineView(
                            remoteLogger: bandBridge.remoteLogger,
                            onSendAll: { bandBridge.sendAllLogsToPC() },
                            onCopyAll: {
                                UIPasteboard.general.string = bandBridge.formattedLogsText()
                                bandBridge.lastImportMessage = "Đã chép \(bandBridge.logs.count) dòng log."
                            },
                            deviceLabel: bandBridge.importedProfile?.name ?? bandBridge.transportMode.shortName
                        )
                    }
                } header: {
                    Text("Công cụ nhà phát triển")
                }

                // 5. Nhật ký gói tin (rút gọn dễ đọc)
                Section {
                    if bandBridge.logs.isEmpty {
                        Text("Chưa có nhật ký.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(bandBridge.logs.prefix(20)) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(entry.formattedTime)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text(entry.level.rawValue)
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundStyle(colorForLevel(entry.level))
                                }
                                Text(entry.message)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .lineLimit(3)
                            }
                            .padding(.vertical, 1)
                        }
                    }
                } header: {
                    HStack {
                        Text("Nhật ký (\(bandBridge.logs.count))")
                        Spacer()
                        Button("Chép") {
                            UIPasteboard.general.string = bandBridge.formattedLogsText()
                        }
                        .font(.caption)
                        .textCase(.none)
                        Button("Xóa") {
                            bandBridge.clearLogs()
                        }
                        .font(.caption)
                        .textCase(.none)
                    }
                }
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    bandBridge.importMiFitnessURL(url)
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    bandBridge.importMiFitnessURL(url)
                }
            }
            .sheet(isPresented: $showingXiaomiLogin) {
                XiaomiCloudAuthSheet()
                    .environmentObject(bandBridge)
            }
            .sheet(isPresented: $bandBridge.showingImportedDevicePicker) {
                MiFitnessDevicePickerSheet(devices: bandBridge.importedDevices)
                    .environmentObject(bandBridge)
            }
            .fileImporter(
                isPresented: $showingRpkImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        bandBridge.installRpkFile(from: url)
                    }
                case .failure(let error):
                    bandBridge.rpkInstallStatus = "Lỗi chọn file .rpk: \(error.localizedDescription)"
                }
            }
        }
    }

    private func openMiFitnessApp() {
        for scheme in ["mihealth://", "xiaomiwear://", "mifit://"] {
            if let url = URL(string: scheme), UIApplication.shared.canOpenURL(url) {
                openURL(url)
                return
            }
        }
        bandBridge.lastImportMessage = "Không mở được Mi Fitness."
    }

    private func colorForLevel(_ level: LogEntry.Level) -> Color {
        switch level {
        case .info: return accentBlue
        case .ble: return accentEmerald
        case .warn: return .orange
        case .error: return .red
        }
    }
}

private struct RemoteDebugInlineView: View {
    @ObservedObject var remoteLogger: RemoteDebugLogger
    let onSendAll: () -> Void
    let onCopyAll: () -> Void
    let deviceLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Gửi log trực tiếp lên PC (Wi-Fi)", isOn: $remoteLogger.isEnabled)
            TextField("http://192.168.1.10:8765/log", text: $remoteLogger.serverURLString)
                .font(.caption.monospaced())
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Text("Trạng thái: \(remoteLogger.lastSendStatus) • \(remoteLogger.sentCount) dòng")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Ping PC") { remoteLogger.testConnection(deviceLabel: deviceLabel) }
                    .buttonStyle(.bordered)
                Button("Gửi log") { onSendAll() }
                    .buttonStyle(.bordered)
                Button("Chép") { onCopyAll() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }
}
