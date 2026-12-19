import SwiftUI
import MapKit

struct NavigationTabView: View {
    @EnvironmentObject private var navigationManager: NavigationManager
    @EnvironmentObject private var bandBridge: BandBridgeManager

    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var is3DMode: Bool = false
    @State private var showingSearchSheet: Bool = false

    private let darkBannerGreen = Color(red: 0.05, green: 0.34, blue: 0.21)
    private let accentEmerald = Color(red: 0.14, green: 0.78, blue: 0.42)

    var body: some View {
        ZStack {
            // Center live MapKit map
            Map(position: $cameraPosition) {
                UserAnnotation()

                if navigationManager.routeCoordinates.count >= 2 {
                    MapPolyline(coordinates: navigationManager.routeCoordinates)
                        .stroke(
                            Color(red: 0.20, green: 0.62, blue: 1.0),
                            style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
                        )
                }

                // Current user / simulated puck
                Annotation("Vị trí", coordinate: navigationManager.userCoordinate) {
                    ZStack {
                        Circle()
                            .fill(accentEmerald.opacity(0.28))
                            .frame(width: 30, height: 30)
                        Circle()
                            .fill(Color(red: 0.15, green: 0.56, blue: 1.0))
                            .frame(width: 14, height: 14)
                        Circle()
                            .stroke(Color.white, lineWidth: 2.5)
                            .frame(width: 14, height: 14)
                    }
                    .rotationEffect(.degrees(navigationManager.heading))
                }

                // Destination marker
                if let endCoord = navigationManager.routeCoordinates.last {
                    Marker(navigationManager.destinationName, systemImage: "flag.checkered", coordinate: endCoord)
                        .tint(.red)
                }
            }
            .mapStyle(is3DMode ? .standard(elevation: .realistic) : .standard(elevation: .flat))
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            .ignoresSafeArea(edges: .top)
            .onAppear {
                recenterCamera(animated: false)
            }
            .onChange(of: navigationManager.userCoordinate.latitude) { _, _ in
                if navigationManager.isNavigating {
                    recenterCamera(animated: true)
                }
            }

            // Floating HUD overlay
            VStack(spacing: 12) {
                topTurnBanner
                    .padding(.horizontal, 14)
                    .padding(.top, 8)

                HStack {
                    Spacer()
                    mapSideControls
                        .padding(.trailing, 14)
                }

                Spacer()

                bottomNavigationCard
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .sheet(isPresented: $showingSearchSheet) {
            DestinationSearchSheet()
                .environmentObject(navigationManager)
        }
    }

    // MARK: - Top Dark Green Banner

    private var topTurnBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 58, height: 58)
                    DirectionIconView(direction: navigationManager.currentStep.direction, size: 30)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(NavFormatter.distance(navigationManager.distanceToNextTurnMeters))
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                        .minimumScaleFactor(0.8)

                    Text(navigationManager.currentStep.streetName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
            }

            HStack {
                StatusBadgeView(state: bandBridge.connectionState, mode: bandBridge.transportMode)
                Spacer()
                if navigationManager.isSimulating {
                    Label("Đang mô phỏng", systemImage: "play.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.9))
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [darkBannerGreen, Color(red: 0.03, green: 0.24, blue: 0.15)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(accentEmerald.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }

    // MARK: - Right Map Controls (2D/3D, Recenter, Search)

    private var mapSideControls: some View {
        VStack(spacing: 10) {
            Button {
                is3DMode.toggle()
                recenterCamera(animated: true)
            } label: {
                Text(is3DMode ? "3D" : "2D")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
            }
            .accessibilityLabel("Chuyển chế độ bản đồ 2D hoặc 3D")

            Button {
                recenterCamera(animated: true)
            } label: {
                Image(systemName: "location.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accentEmerald)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
            }
            .accessibilityLabel("Căn giữa vị trí hiện tại")

            Button {
                showingSearchSheet = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
            }
            .accessibilityLabel("Tìm điểm đến")
        }
        .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
    }

    // MARK: - Bottom Control & Telemetry Card

    private var bottomNavigationCard: some View {
        VStack(spacing: 12) {
            // Distance + instruction + speed readout
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(navigationManager.currentStep.instruction)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    HStack(spacing: 8) {
                        Label(
                            "Còn \(NavFormatter.distance(navigationManager.totalRemainingMeters))",
                            systemImage: "point.topleft.down.curvedto.point.bottomright.up"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        Text("•")
                            .foregroundStyle(.secondary)

                        Text(navigationManager.destinationName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                // Speedometer pill (km/h)
                VStack(spacing: 0) {
                    Text(String(format: "%.0f", max(0, navigationManager.speedKmh)))
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                    Text("km/h")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accentEmerald)
                }
                .frame(width: 64, height: 54)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // Primary action button(s)
            if navigationManager.isNavigating {
                Button(role: .destructive) {
                    navigationManager.stopNavigation()
                } label: {
                    HStack {
                        Image(systemName: "stop.fill")
                        Text("Dừng dẫn đường")
                            .fontWeight(.bold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .foregroundStyle(.white)
                    .background(Color(red: 0.86, green: 0.20, blue: 0.22), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            } else {
                HStack(spacing: 10) {
                    Button {
                        showingSearchSheet = true
                    } label: {
                        HStack {
                            Image(systemName: "magnifyingglass")
                            Text("Chọn đích")
                                .fontWeight(.semibold)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .foregroundStyle(.white)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    Button {
                        navigationManager.startNavigation(simulate: true)
                    } label: {
                        HStack {
                            Image(systemName: "location.north.fill")
                            Text("Bắt đầu dẫn đường")
                                .fontWeight(.bold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .foregroundStyle(.black)
                        .background(accentEmerald, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            }

            // Compact status / telemetry bar
            telemetryBar
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(red: 0.08, green: 0.10, blue: 0.13).opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
    }

    private var telemetryBar: some View {
        let stats = bandBridge.telemetry
        return HStack(spacing: 0) {
            telemetryCell(title: "Hướng", value: stats.direction.shortLabel)
            telemetryDivider
            telemetryCell(title: "Cách", value: NavFormatter.distance(stats.distanceMeters))
            telemetryDivider
            telemetryCell(title: "Lúc", value: stats.formattedTimestamp)
            telemetryDivider
            telemetryCell(title: "Map", value: NavFormatter.payloadKB(stats.mapPayloadBytes))
            telemetryDivider
            telemetryCell(title: "Render", value: NavFormatter.milliseconds(stats.renderTimeMs))
            telemetryDivider
            telemetryCell(title: "BLE", value: NavFormatter.milliseconds(stats.bleSendTimeMs))
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
        )
    }

    private func telemetryCell(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(Color(red: 0.85, green: 0.94, blue: 1.0))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
    }

    private var telemetryDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.10))
            .frame(width: 1, height: 22)
    }

    private func recenterCamera(animated: Bool) {
        let camera = MapCamera(
            centerCoordinate: navigationManager.userCoordinate,
            distance: is3DMode ? 650 : 950,
            heading: navigationManager.isNavigating ? navigationManager.heading : 0,
            pitch: is3DMode ? 55 : 0
        )
        if animated {
            withAnimation(.linear(duration: 0.28)) {
                cameraPosition = .camera(camera)
            }
        } else {
            cameraPosition = .camera(camera)
        }
    }
}
