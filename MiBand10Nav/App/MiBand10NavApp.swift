import SwiftUI

@main
struct MiBand10NavApp: App {
    @StateObject private var navigationManager = NavigationManager()
    @StateObject private var bandBridge = BandBridgeManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(navigationManager)
                .environmentObject(bandBridge)
                .preferredColorScheme(.dark)
                .onAppear {
                    wireNavigationToBridge()
                    // Render an initial mini-map preview packet immediately on launch
                    navigationManager.emitSnapshot(force: true)
                }
        }
    }

    private func wireNavigationToBridge() {
        navigationManager.onSnapshotUpdate = { [weak bandBridge] coordinate, heading, speedKmh, direction, distanceMeters, streetName, instruction, route, isNavigating, force in
            bandBridge?.pushNavigationUpdate(
                coordinate: coordinate,
                heading: heading,
                speedKmh: speedKmh,
                direction: direction,
                distanceMeters: distanceMeters,
                streetName: streetName,
                instruction: instruction,
                routeCoordinates: route,
                isNavigating: isNavigating,
                force: force
            )
        }
    }
}
