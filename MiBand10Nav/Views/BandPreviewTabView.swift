import SwiftUI

/// Simulates the Xiaomi Mi Band 10 vertical capsule AMOLED screen (212 × 520, true semicircle ends)
/// driven directly by the live Route-Only PNG stream + `BandDisplayConfig`.
struct BandPreviewTabView: View {
    @EnvironmentObject private var bandBridge: BandBridgeManager
    @EnvironmentObject private var navigationManager: NavigationManager

    private let accentEmerald = Color(red: 0.14, green: 0.78, blue: 0.42)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    StatusBadgeView(state: bandBridge.connectionState, mode: bandBridge.transportMode)
                        .padding(.top, 6)

                    if bandBridge.transportMode == .mock || !bandBridge.connectionState.isConnected {
                        Button {
                            bandBridge.switchToRealAndConnectSavedBand()
                        } label: {
                            Label("Chuyển sang BLE thật & Kết nối Band 10", systemImage: "antenna.radiowaves.left.and.right")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(accentEmerald.opacity(0.22), in: Capsule())
                                .overlay(Capsule().strokeBorder(accentEmerald.opacity(0.6), lineWidth: 1))
                        }
                        .foregroundStyle(accentEmerald)
                    }

                    // True Mi Band 10 Capsule Hardware Preview (212 x 520)
                    miBandBezel

                    // Quick simulation & push controls
                    HStack(spacing: 10) {
                        Button {
                            bandBridge.applyDisplayConfigToBand()
                        } label: {
                            Label("Áp dụng lên Band", systemImage: "arrow.triangle.2.circlepath")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.10), in: Capsule())
                        }

                        Button {
                            if navigationManager.isNavigating {
                                navigationManager.stopNavigation()
                            } else {
                                navigationManager.startNavigation(simulate: true)
                            }
                        } label: {
                            Label(
                                navigationManager.isNavigating ? "Dừng mô phỏng" : "Chạy mô phỏng",
                                systemImage: navigationManager.isNavigating ? "stop.fill" : "play.fill"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(navigationManager.isNavigating ? Color.red.opacity(0.9) : accentEmerald, in: Capsule())
                        }
                    }

                    if let feedback = bandBridge.lastDisplayApplyFeedback {
                        Text(feedback)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                    }

                    customizationCard
                        .padding(.horizontal, 16)

                    packetInspectorCard
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                }
                .frame(maxWidth: .infinity)
            }
            .background(Color(red: 0.04, green: 0.05, blue: 0.07).ignoresSafeArea())
            .navigationTitle("Giao diện Mi Band 10")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - Mi Band 10 True Capsule Screen (212 × 520 px)

    private var miBandBezel: some View {
        let packet = bandBridge.latestPacket
        let cfg = bandBridge.displayConfig

        return ZStack {
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.24), Color(white: 0.08), Color(white: 0.19)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 228, height: 536)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.68), radius: 22, y: 12)

            Group {
                if cfg.layout == .fullscreen {
                    fullscreenPreviewContent(packet: packet, cfg: cfg)
                } else {
                    splitPreviewContent(packet: packet, cfg: cfg)
                }
            }
            .frame(width: 212, height: 520)
            .clipShape(Capsule())
        }
    }

    private func fullscreenPreviewContent(packet: BandNavigationPacket, cfg: BandDisplayConfig) -> some View {
        ZStack {
            (cfg.mapTheme == .darkAmoled ? Color.black : Color(red: 0.96, green: 0.95, blue: 0.92))

            if let mapImage = bandBridge.latestMiniMapImage {
                Image(uiImage: mapImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 212, height: 520)
                    .clipped()
            } else {
                VStack(spacing: 6) {
                    ProgressView()
                    Text("Đang vẽ tuyến đường...")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 0) {
                if cfg.showClock {
                    TimelineView(.periodic(from: .now, by: 1.0)) { context in
                        Text(NavFormatter.clockFormatter.string(from: context.date))
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                            .padding(.horizontal, 14)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.62), in: Capsule())
                    }
                    .padding(.top, 10)
                }

                HStack {
                    if cfg.showSpeed, packet.speedKmh >= 1 {
                        VStack(spacing: -2) {
                            Text("\(Int(packet.speedKmh.rounded()))")
                                .font(.system(size: 13, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                            Text("km/h")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.88))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.09, green: 0.41, blue: 0.89), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.75), lineWidth: 1)
                        )
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, cfg.showClock ? 10 : 46)

                Spacer()

                // Curved bottom card hugging the Band 10 semicircle bottom arc
                VStack(spacing: 3) {
                    HStack(spacing: 6) {
                        DirectionIconView(
                            direction: packet.direction,
                            size: cfg.largeText ? 29 : 24,
                            foregroundColor: .white
                        )
                        Text(NavFormatter.distance(packet.distanceMeters))
                            .font(.system(size: cfg.largeText ? 27 : 23, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                            .minimumScaleFactor(0.75)
                            .lineLimit(1)
                    }

                    Text(packet.streetName)
                        .font(.system(size: cfg.largeText ? 13.5 : 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 14)
                }
                .padding(.top, 10)
                .padding(.bottom, 18)
                .frame(maxWidth: .infinity)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 24,
                        bottomLeadingRadius: 88,
                        bottomTrailingRadius: 88,
                        topTrailingRadius: 24,
                        style: .continuous
                    )
                    .fill(Color(red: 0.04, green: 0.06, blue: 0.09).opacity(cfg.cardAlpha))
                )
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    private func splitPreviewContent(packet: BandNavigationPacket, cfg: BandDisplayConfig) -> some View {
        ZStack {
            Color.black

            VStack(spacing: 6) {
                if cfg.showClock {
                    TimelineView(.periodic(from: .now, by: 1.0)) { context in
                        Text(NavFormatter.clockFormatter.string(from: context.date))
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                    }
                    .padding(.top, 12)
                }

                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        DirectionIconView(
                            direction: packet.direction,
                            size: cfg.largeText ? 28 : 24,
                            foregroundColor: accentEmerald
                        )
                        Text(NavFormatter.distance(packet.distanceMeters))
                            .font(.system(size: cfg.largeText ? 26 : 22, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                            .lineLimit(1)
                    }

                    Text(packet.streetName)
                        .font(.system(size: cfg.largeText ? 13 : 11.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 12)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 34,
                        bottomLeadingRadius: 16,
                        bottomTrailingRadius: 16,
                        topTrailingRadius: 34,
                        style: .continuous
                    )
                    .fill(Color(red: 0.05, green: 0.24, blue: 0.15))
                )
                .padding(.horizontal, 10)
                .padding(.top, cfg.showClock ? 0 : 28)

                ZStack(alignment: .topLeading) {
                    if let mapImage = bandBridge.latestMiniMapImage {
                        Image(uiImage: mapImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 196, height: 332)
                            .clipped()
                    } else {
                        Color.black
                            .frame(width: 196, height: 332)
                    }

                    if cfg.showSpeed, packet.speedKmh >= 1 {
                        Text("\(Int(packet.speedKmh.rounded())) km/h")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color(red: 0.09, green: 0.41, blue: 0.89), in: Capsule())
                            .padding(8)
                    }
                }
                .frame(width: 196, height: 332)
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 18,
                        bottomLeadingRadius: 88,
                        bottomTrailingRadius: 88,
                        topTrailingRadius: 18,
                        style: .continuous
                    )
                )

                Spacer(minLength: 6)
            }
        }
    }

    // MARK: - Watch Display Customization Card

    private var customizationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tuỳ chỉnh giao diện trên Mi Band 10")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            Picker("Bố cục", selection: $bandBridge.displayConfig.layout) {
                ForEach(BandDisplayLayout.allCases) { layout in
                    Text(layout.displayName).tag(layout)
                }
            }
            .pickerStyle(.segmented)

            Picker("Chế độ nền", selection: $bandBridge.displayConfig.mapTheme) {
                ForEach(BandMapTheme.allCases) { theme in
                    Text(theme.displayName).tag(theme)
                }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Tầm nhìn tuyến đường (Zoom)")
                        .font(.subheadline)
                    Spacer()
                    Text("\(Int(bandBridge.displayConfig.zoomMeters.rounded())) m")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $bandBridge.displayConfig.zoomMeters, in: 180...560, step: 20)
            }

            Toggle("Chỉ vẽ tuyến đường (Tắt nền MapKit)", isOn: Binding(
                get: { !bandBridge.displayConfig.showMapBackground },
                set: { bandBridge.displayConfig.showMapBackground = !$0 }
            ))
            .font(.subheadline)

            Toggle("Hiện đồng hồ trên vòng", isOn: $bandBridge.displayConfig.showClock)
                .font(.subheadline)
            Toggle("Hiện tốc độ (km/h)", isOn: $bandBridge.displayConfig.showSpeed)
                .font(.subheadline)
            Toggle("Chữ chỉ dẫn cỡ lớn", isOn: $bandBridge.displayConfig.largeText)
                .font(.subheadline)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Độ đậm nền thẻ chỉ dẫn")
                        .font(.subheadline)
                    Spacer()
                    Text("\(Int((bandBridge.displayConfig.cardAlpha * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $bandBridge.displayConfig.cardAlpha, in: 0.60...0.95, step: 0.05)
            }
        }
        .padding(14)
        .background(Color(red: 0.09, green: 0.11, blue: 0.15), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Packet Inspector

    private var packetInspectorCard: some View {
        let packet = bandBridge.latestPacket
        let stats = bandBridge.telemetry

        return VStack(alignment: .leading, spacing: 10) {
            Text("Luồng gói tin trực tiếp (Route-Only PNG)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                metricBox(label: "Sequence", value: "#\(packet.sequenceNumber)")
                metricBox(label: "Heading", value: String(format: "%.0f°", packet.heading))
                metricBox(label: "Ảnh tuyến PNG", value: "\(packet.miniMapBytes.count) B (\(NavFormatter.payloadKB(packet.miniMapBytes.count)))")
                metricBox(label: "Gói BLE", value: "\(stats.framedPacketBytes) B (\(stats.chunksSent) chunk)")
                metricBox(label: "Thời gian render", value: NavFormatter.milliseconds(stats.renderTimeMs))
                metricBox(label: "Thời gian gửi BLE", value: NavFormatter.milliseconds(stats.bleSendTimeMs))
            }
        }
        .padding(14)
        .background(Color(red: 0.09, green: 0.11, blue: 0.15), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func metricBox(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.bold).monospaced())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
