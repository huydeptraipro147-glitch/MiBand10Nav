import SwiftUI

struct XiaomiCloudAuthSheet: View {
    @EnvironmentObject private var bandBridge: BandBridgeManager
    @Environment(\.dismiss) private var dismiss

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var region: String = "sg"
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?
    @State private var verificationURL: URL?
    @State private var devices: [XiaomiCloudDevice] = []

    private let authService = XiaomiCloudAuthService()
    private let accentEmerald = Color(red: 0.14, green: 0.78, blue: 0.42)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Email / SĐT / Xiaomi ID", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)

                    SecureField("Mật khẩu Xiaomi", text: $password)
                        .textContentType(.password)

                    Picker("Máy chủ vùng", selection: $region) {
                        ForEach(XiaomiCloudAuthService.supportedRegions, id: \.code) { item in
                            Text(item.label).tag(item.code)
                        }
                    }

                    Text("Mật khẩu chỉ gửi trực tiếp qua HTTPS tới account.xiaomi.com và KHÔNG được lưu hoặc ghi log trên thiết bị.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Đăng nhập tài khoản Xiaomi")
                }

                Section {
                    Button {
                        Task { await loginAndFetch() }
                    } label: {
                        HStack {
                            Spacer()
                            if isLoading {
                                ProgressView()
                                    .tint(.black)
                            } else {
                                Label("Lấy Auth Key từ Xiaomi Cloud", systemImage: "key.fill")
                                    .fontWeight(.bold)
                            }
                            Spacer()
                        }
                    }
                    .listRowBackground(accentEmerald)
                    .foregroundStyle(.black)
                    .disabled(isLoading || username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)

                        if let verificationURL {
                            Link(destination: verificationURL) {
                                Label("Mở trang xác minh chính thức Xiaomi", systemImage: "safari")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                    } header: {
                        Text("Trạng thái")
                    }
                }

                if !devices.isEmpty {
                    Section {
                        ForEach(devices) { device in
                            Button {
                                applyDevice(device)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(device.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        if device.model.lowercased().contains("o66") || device.name.lowercased().contains("band 10") {
                                            Text("BAND 10")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(.black)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(accentEmerald, in: Capsule())
                                        }
                                    }
                                    Text("Model: \(device.model.isEmpty ? "—" : device.model)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text("MAC: \(device.mac.isEmpty ? "—" : device.mac) • Key: \(maskToken(device.token))")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    } header: {
                        Text("Chọn thiết bị (\(devices.count))")
                    }
                }
            }
            .navigationTitle("Đăng nhập Xiaomi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") {
                        password = ""
                        dismiss()
                    }
                }
            }
        }
    }

    private func loginAndFetch() async {
        isLoading = true
        errorMessage = nil
        verificationURL = nil
        devices = []

        let pwd = password
        defer {
            isLoading = false
            // Clear password from memory immediately after request completes
            password = ""
        }

        do {
            let fetched = try await authService.fetchDevices(
                username: username,
                password: pwd,
                region: region
            )
            // Sort Mi Band 10 / o66gl to the top
            devices = fetched.sorted { lhs, rhs in
                let lHit = lhs.model.lowercased().contains("o66") || lhs.name.lowercased().contains("band 10")
                let rHit = rhs.model.lowercased().contains("o66") || rhs.name.lowercased().contains("band 10")
                return lHit && !rHit
            }

            if devices.isEmpty {
                errorMessage = "Đăng nhập thành công nhưng không thấy thiết bị nào ở vùng '\(region)'. Hãy thử đổi vùng (sg / cn / de)."
            }
        } catch let authError as XiaomiCloudAuthError {
            errorMessage = authError.localizedDescription
            if case .requiresVerification(let url, _) = authError {
                verificationURL = url
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applyDevice(_ device: XiaomiCloudDevice) {
        let displayName = device.model.isEmpty ? device.name : "\(device.name) (\(device.model))"
        bandBridge.saveManualProfile(
            name: displayName,
            mac: device.mac,
            authKey: device.token
        )
        if bandBridge.transportMode != .real {
            bandBridge.transportMode = .real
        }
        bandBridge.startScan()
        dismiss()
    }

    private func maskToken(_ token: String) -> String {
        guard token.count >= 8 else { return token.isEmpty ? "Chưa có" : "••••" }
        return "\(token.prefix(4))••••\(token.suffix(4))"
    }
}
