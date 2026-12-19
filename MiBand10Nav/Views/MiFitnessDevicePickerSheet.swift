import SwiftUI

struct MiFitnessDevicePickerSheet: View {
    @EnvironmentObject private var bandBridge: BandBridgeManager
    @Environment(\.dismiss) private var dismiss

    let devices: [MiFitnessDevice]
    private let accentEmerald = Color(red: 0.14, green: 0.78, blue: 0.42)

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(devices) { device in
                        Button {
                            bandBridge.selectImportedDevice(device)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(device.name)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.primary)

                                    if device.isCurrent {
                                        Text("Đang kết nối")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.black)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(accentEmerald, in: Capsule())
                                    }

                                    Text(device.encryptKey != nil ? "Có AuthKey" : "Không có AuthKey")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(device.encryptKey != nil ? .white : .secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            device.encryptKey != nil ? Color.blue.opacity(0.85) : Color.white.opacity(0.12),
                                            in: Capsule()
                                        )
                                }

                                if !device.model.isEmpty {
                                    Text("Model: \(device.model) \(device.region.isEmpty ? "" : "• Vùng \(device.region)")")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                Text("MAC: \(device.mac.isEmpty ? "—" : device.mac) • Key: \(device.maskedAuthKey)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)

                                if let uuid = device.peripheralID {
                                    Text("BLE UUID: \(uuid.uuidString)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(Color(red: 0.24, green: 0.68, blue: 1.0))
                                        .lineLimit(1)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } header: {
                    Text("Thiết bị tìm thấy trong MHWCahe (\(devices.count))")
                } footer: {
                    Text("Chạm một thiết bị để tự động nạp AuthKey, lưu BLE UUID và kết nối thẳng tới Mi Band 10 mà không cần quét.")
                }
            }
            .navigationTitle("Chọn thiết bị Mi Fitness")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}
