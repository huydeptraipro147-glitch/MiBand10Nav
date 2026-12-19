import Foundation
import CoreLocation
import MapKit
import Combine

/// Handles CoreLocation GPS/heading, MapKit MKLocalSearch destination picker,
/// MKDirections routing, and an optional live demo simulation for testing without moving.
@MainActor
final class NavigationManager: NSObject, ObservableObject {
    // MARK: - Published State

    @Published var userCoordinate = CLLocationCoordinate2D(latitude: 10.7726, longitude: 106.6980) // Chợ Bến Thành
    @Published var heading: Double = 32
    @Published var speedKmh: Double = 0
    @Published var isNavigating: Bool = false
    @Published var isSimulating: Bool = false
    @Published var isLoadingRoute: Bool = false
    @Published var routeError: String?

    @Published var destinationName: String = "Bưu điện Trung tâm TP.HCM"
    @Published var routeCoordinates: [CLLocationCoordinate2D] = []
    @Published var steps: [NavigationStep] = []
    @Published var currentStepIndex: Int = 0
    @Published var distanceToNextTurnMeters: Int = 890
    @Published var totalRemainingMeters: Int = 1450

    // MKLocalSearch state
    @Published var searchQuery: String = ""
    @Published var searchResults: [MKMapItem] = []
    @Published var isSearching: Bool = false

    // Callback emitted whenever navigation state updates should be mirrored to Mi Band 10
    var onSnapshotUpdate: ((_ coordinate: CLLocationCoordinate2D, _ heading: Double, _ speedKmh: Double, _ direction: TurnDirection, _ distanceMeters: Int, _ streetName: String, _ instruction: String, _ route: [CLLocationCoordinate2D], _ isNavigating: Bool, _ force: Bool) -> Void)?

    var currentStep: NavigationStep {
        guard steps.indices.contains(currentStepIndex) else {
            return NavigationStep(
                direction: .straight,
                distanceMeters: distanceToNextTurnMeters,
                streetName: "Đường Nguyễn Huệ",
                instruction: "Đi thẳng trên Đường Nguyễn Huệ",
                coordinate: userCoordinate
            )
        }
        return steps[currentStepIndex]
    }

    // MARK: - Private Services

    private let locationManager = CLLocationManager()
    private var simulationTimer: Timer?
    private var simulationIndex: Int = 0
    private var simulatedTotalMeters: Int = 1490
    private var simulatedTrack: [(coordinate: CLLocationCoordinate2D, heading: Double, progress: Double)] = []

    static let demoDestinations: [(name: String, subtitle: String, coordinate: CLLocationCoordinate2D)] = [
        ("Bưu điện Trung tâm TP.HCM", "2 Công xã Paris, Q.1", CLLocationCoordinate2D(latitude: 10.7798, longitude: 106.6999)),
        ("Phố đi bộ Nguyễn Huệ", "Bến Nghé, Quận 1", CLLocationCoordinate2D(latitude: 10.7745, longitude: 106.7037)),
        ("Dinh Độc Lập", "135 Nam Kỳ Khởi Nghĩa, Q.1", CLLocationCoordinate2D(latitude: 10.7769, longitude: 106.6953)),
        ("Landmark 81", "720A Điện Biên Phủ, Bình Thạnh", CLLocationCoordinate2D(latitude: 10.7949, longitude: 106.7218))
    ]

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 5
        locationManager.headingFilter = 5
        loadDefaultDemoRoute()
    }

    func requestLocationPermissions() {
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
        locationManager.startUpdatingHeading()
    }

    // MARK: - Demo Route & Simulation

    func loadDefaultDemoRoute() {
        let coords: [CLLocationCoordinate2D] = [
            CLLocationCoordinate2D(latitude: 10.7726, longitude: 106.6980),
            CLLocationCoordinate2D(latitude: 10.7734, longitude: 106.6996),
            CLLocationCoordinate2D(latitude: 10.7742, longitude: 106.7012),
            CLLocationCoordinate2D(latitude: 10.7751, longitude: 106.7024),
            CLLocationCoordinate2D(latitude: 10.7763, longitude: 106.7016),
            CLLocationCoordinate2D(latitude: 10.7776, longitude: 106.7007),
            CLLocationCoordinate2D(latitude: 10.7788, longitude: 106.6998),
            CLLocationCoordinate2D(latitude: 10.7798, longitude: 106.6999)
        ]
        self.routeCoordinates = coords
        self.steps = [
            NavigationStep(
                direction: .straight,
                distanceMeters: 890,
                streetName: "Đường Lê Lợi",
                instruction: "Đi thẳng trên Đường Lê Lợi",
                coordinate: coords[0]
            ),
            NavigationStep(
                direction: .left,
                distanceMeters: 420,
                streetName: "Đường Nguyễn Huệ",
                instruction: "Rẽ trái vào Đường Nguyễn Huệ",
                coordinate: coords[3]
            ),
            NavigationStep(
                direction: .slightRight,
                distanceMeters: 180,
                streetName: "Công xã Paris",
                instruction: "Chếch phải tới Công xã Paris",
                coordinate: coords[6]
            ),
            NavigationStep(
                direction: .arrive,
                distanceMeters: 0,
                streetName: "Bưu điện Trung tâm",
                instruction: "Đã tới đích: Bưu điện Trung tâm TP.HCM",
                coordinate: coords[7]
            )
        ]
        self.currentStepIndex = 0
        self.distanceToNextTurnMeters = 890
        self.totalRemainingMeters = 1490
        self.userCoordinate = coords[0]
        self.heading = bearing(from: coords[0], to: coords[1])
    }

    func startNavigation(simulate: Bool = true) {
        if routeCoordinates.isEmpty {
            loadDefaultDemoRoute()
        }
        isNavigating = true
        routeError = nil
        currentStepIndex = 0
        distanceToNextTurnMeters = steps.first?.distanceMeters ?? 890

        if simulate {
            startSimulation()
        } else {
            stopSimulation()
            requestLocationPermissions()
            speedKmh = max(0, speedKmh)
        }

        emitSnapshot(force: true)
    }

    func stopNavigation() {
        isNavigating = false
        stopSimulation()
        speedKmh = 0
        emitSnapshot(force: true)
    }

    private func startSimulation() {
        stopSimulation()
        isSimulating = true
        simulationIndex = 0
        speedKmh = 34
        simulatedTotalMeters = max(400, totalRemainingMeters)
        buildSimulatedTrack()

        // Smooth 0.3s interpolation ticks in .common RunLoop mode so scrolling never pauses simulation
        let timer = Timer(timeInterval: 0.30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.advanceSimulationTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        simulationTimer = timer
    }

    private func buildSimulatedTrack() {
        guard routeCoordinates.count >= 2 else {
            simulatedTrack = []
            return
        }
        var points: [(CLLocationCoordinate2D, Double, Double)] = []
        let stepMeters = 3.0

        var segmentLengths: [Double] = []
        var totalMeters = 0.0
        for i in 0..<(routeCoordinates.count - 1) {
            let a = CLLocation(latitude: routeCoordinates[i].latitude, longitude: routeCoordinates[i].longitude)
            let b = CLLocation(latitude: routeCoordinates[i + 1].latitude, longitude: routeCoordinates[i + 1].longitude)
            let d = max(1.0, a.distance(from: b))
            segmentLengths.append(d)
            totalMeters += d
        }

        var walked = 0.0
        for i in 0..<(routeCoordinates.count - 1) {
            let start = routeCoordinates[i]
            let end = routeCoordinates[i + 1]
            let dist = segmentLengths[i]
            let brg = bearing(from: start, to: end)
            let subCount = max(1, Int(ceil(dist / stepMeters)))
            for s in 0..<subCount {
                let t = Double(s) / Double(subCount)
                let lat = start.latitude + (end.latitude - start.latitude) * t
                let lon = start.longitude + (end.longitude - start.longitude) * t
                let prog = (walked + dist * t) / max(1.0, totalMeters)
                points.append((CLLocationCoordinate2D(latitude: lat, longitude: lon), brg, prog))
            }
            walked += dist
        }
        if let last = routeCoordinates.last {
            let lastBrg = points.last?.1 ?? heading
            points.append((last, lastBrg, 1.0))
        }
        simulatedTrack = points
    }

    private func stopSimulation() {
        isSimulating = false
        simulationTimer?.invalidate()
        simulationTimer = nil
    }

    private func advanceSimulationTick() {
        guard isNavigating else { return }
        if simulatedTrack.isEmpty {
            buildSimulatedTrack()
        }
        guard !simulatedTrack.isEmpty else { return }

        simulationIndex = (simulationIndex + 1) % simulatedTrack.count
        let sample = simulatedTrack[simulationIndex]
        userCoordinate = sample.coordinate

        // Shortest-angle lerp for smooth heading rotation
        let delta = ((sample.heading - heading + 540).truncatingRemainder(dividingBy: 360)) - 180
        heading = (heading + delta * 0.35 + 360).truncatingRemainder(dividingBy: 360)

        let targetSpeed = 30.0 + 6.0 * sin(Double(simulationIndex) * 0.08)
        speedKmh = speedKmh * 0.8 + targetSpeed * 0.2

        let prog = sample.progress
        let newStepIdx = min(steps.count - 1, Int(prog * Double(steps.count)))
        currentStepIndex = newStepIdx

        if steps.indices.contains(newStepIdx) {
            let stepBase = max(40, steps[newStepIdx].distanceMeters)
            let localFrac = (prog * Double(steps.count)).truncatingRemainder(dividingBy: 1.0)
            let remainingInStep = Int((Double(stepBase) * (1.0 - localFrac)).rounded())
            distanceToNextTurnMeters = (steps[newStepIdx].direction == .arrive) ? 0 : max(10, remainingInStep)
        }

        totalRemainingMeters = max(0, Int(((1.0 - prog) * Double(simulatedTotalMeters)).rounded()))
        emitSnapshot(force: false)
    }

    // MARK: - MKLocalSearch & MKDirections

    func searchDestinations() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            return
        }

        isSearching = true
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        request.region = MKCoordinateRegion(
            center: userCoordinate,
            latitudinalMeters: 15_000,
            longitudinalMeters: 15_000
        )

        let search = MKLocalSearch(request: request)
        search.start { [weak self] response, error in
            Task { @MainActor in
                guard let self else { return }
                self.isSearching = false
                if let error {
                    self.routeError = error.localizedDescription
                    self.searchResults = []
                    return
                }
                self.searchResults = response?.mapItems ?? []
            }
        }
    }

    func selectDestination(name: String, coordinate: CLLocationCoordinate2D) {
        destinationName = name
        isLoadingRoute = true
        routeError = nil

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: userCoordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        request.transportType = .automobile

        let directions = MKDirections(request: request)
        directions.calculate { [weak self] response, error in
            Task { @MainActor in
                guard let self else { return }
                self.isLoadingRoute = false

                guard let route = response?.routes.first else {
                    // Graceful offline fallback straight line
                    self.routeError = error?.localizedDescription ?? "Không tính được tuyến đường, dùng lộ trình mẫu."
                    self.buildFallbackRoute(to: coordinate, name: name)
                    return
                }

                let pointCount = route.polyline.pointCount
                var coords = Array(repeating: CLLocationCoordinate2D(), count: pointCount)
                route.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: pointCount))
                self.routeCoordinates = coords

                let parsedSteps = route.steps.compactMap { step -> NavigationStep? in
                    let text = step.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty || step.distance > 0 else { return nil }
                    let coord = step.polyline.pointCount > 0 ? step.polyline.coordinate : coordinate
                    let inferredDirection = TurnDirection.from(instruction: text)
                    let street = text.isEmpty ? name : text
                    return NavigationStep(
                        direction: inferredDirection,
                        distanceMeters: Int(step.distance.rounded()),
                        streetName: street,
                        instruction: text.isEmpty ? "Đi theo lộ trình" : text,
                        coordinate: coord
                    )
                }

                self.steps = parsedSteps.isEmpty ? self.steps : parsedSteps
                self.currentStepIndex = 0
                self.distanceToNextTurnMeters = self.steps.first?.distanceMeters ?? Int(route.distance.rounded())
                self.totalRemainingMeters = Int(route.distance.rounded())
                self.isNavigating = true
                self.startSimulation()
                self.emitSnapshot(force: true)
            }
        }
    }

    private func buildFallbackRoute(to target: CLLocationCoordinate2D, name: String) {
        let mid = CLLocationCoordinate2D(
            latitude: (userCoordinate.latitude + target.latitude) / 2.0,
            longitude: (userCoordinate.longitude + target.longitude) / 2.0
        )
        routeCoordinates = [userCoordinate, mid, target]
        let dist = Int(
            CLLocation(latitude: userCoordinate.latitude, longitude: userCoordinate.longitude)
                .distance(from: CLLocation(latitude: target.latitude, longitude: target.longitude))
                .rounded()
        )
        steps = [
            NavigationStep(
                direction: .straight,
                distanceMeters: max(100, dist),
                streetName: name,
                instruction: "Hướng về \(name)",
                coordinate: userCoordinate
            ),
            NavigationStep(
                direction: .arrive,
                distanceMeters: 0,
                streetName: name,
                instruction: "Đã tới đích: \(name)",
                coordinate: target
            )
        ]
        currentStepIndex = 0
        distanceToNextTurnMeters = max(100, dist)
        totalRemainingMeters = max(100, dist)
        isNavigating = true
        startSimulation()
        emitSnapshot(force: true)
    }

    func emitSnapshot(force: Bool) {
        let step = currentStep
        onSnapshotUpdate?(
            userCoordinate,
            heading,
            speedKmh,
            step.direction,
            distanceToNextTurnMeters,
            step.streetName,
            step.instruction,
            routeCoordinates,
            isNavigating,
            force
        )
    }

    private func bearing(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) -> Double {
        let lat1 = start.latitude * .pi / 180.0
        let lon1 = start.longitude * .pi / 180.0
        let lat2 = end.latitude * .pi / 180.0
        let lon2 = end.longitude * .pi / 180.0
        let dLon = lon2 - lon1
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let degrees = atan2(y, x) * 180.0 / .pi
        return (degrees + 360.0).truncatingRemainder(dividingBy: 360.0)
    }
}

// MARK: - CLLocationManagerDelegate

extension NavigationManager: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in
            guard !self.isSimulating else { return }
            self.userCoordinate = latest.coordinate
            if latest.speed >= 0 {
                self.speedKmh = latest.speed * 3.6
            }
            if latest.course >= 0 {
                self.heading = latest.course
            }
            if self.isNavigating {
                self.emitSnapshot(force: false)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        Task { @MainActor in
            guard !self.isSimulating else { return }
            self.heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        }
    }
}
