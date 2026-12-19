import Foundation
import CoreLocation

// MARK: - Turn Direction

enum TurnDirection: UInt8, CaseIterable, Codable, Identifiable {
    case straight = 0
    case slightRight = 1
    case right = 2
    case sharpRight = 3
    case uTurnRight = 4
    case uTurnLeft = 5
    case sharpLeft = 6
    case left = 7
    case slightLeft = 8
    case arrive = 9
    case roundabout = 10
    case start = 11

    var id: UInt8 { rawValue }

    var symbolName: String {
        switch self {
        case .straight: return "arrow.up"
        case .slightRight: return "arrow.up.right"
        case .right: return "arrow.turn.up.right"
        case .sharpRight: return "arrow.turn.down.right"
        case .uTurnRight: return "arrow.uturn.right"
        case .uTurnLeft: return "arrow.uturn.left"
        case .sharpLeft: return "arrow.turn.down.left"
        case .left: return "arrow.turn.up.left"
        case .slightLeft: return "arrow.up.left"
        case .arrive: return "flag.checkered"
        case .roundabout: return "arrow.triangle.2.circlepath"
        case .start: return "location.north.fill"
        }
    }

    var shortLabel: String {
        switch self {
        case .straight: return "Đi thẳng"
        case .slightRight: return "Chếch phải"
        case .right: return "Rẽ phải"
        case .sharpRight: return "Rẽ gắt phải"
        case .uTurnRight: return "Quay đầu phải"
        case .uTurnLeft: return "Quay đầu trái"
        case .sharpLeft: return "Rẽ gắt trái"
        case .left: return "Rẽ trái"
        case .slightLeft: return "Chếch trái"
        case .arrive: return "Đã tới đích"
        case .roundabout: return "Vòng xuyến"
        case .start: return "Bắt đầu"
        }
    }

    /// Infer turn direction from MapKit instruction text (supports English & Vietnamese phrases).
    static func from(instruction: String) -> TurnDirection {
        let lower = instruction.lowercased()
        if lower.contains("arrive") || lower.contains("destination") || lower.contains("đích") || lower.contains("tới nơi") {
            return .arrive
        }
        if lower.contains("u-turn") || lower.contains("quay đầu") {
            return lower.contains("left") || lower.contains("trái") ? .uTurnLeft : .uTurnRight
        }
        if lower.contains("roundabout") || lower.contains("traffic circle") || lower.contains("vòng xuyến") || lower.contains("bùng binh") {
            return .roundabout
        }
        if lower.contains("slight right") || lower.contains("keep right") || lower.contains("chếch phải") || lower.contains("đi bên phải") {
            return .slightRight
        }
        if lower.contains("slight left") || lower.contains("keep left") || lower.contains("chếch trái") || lower.contains("đi bên trái") {
            return .slightLeft
        }
        if lower.contains("sharp right") || lower.contains("rẽ gắt phải") {
            return .sharpRight
        }
        if lower.contains("sharp left") || lower.contains("rẽ gắt trái") {
            return .sharpLeft
        }
        if lower.contains("turn right") || lower.contains("right onto") || lower.contains("rẽ phải") {
            return .right
        }
        if lower.contains("turn left") || lower.contains("left onto") || lower.contains("rẽ trái") {
            return .left
        }
        if lower.contains("start") || lower.contains("depart") || lower.contains("bắt đầu") {
            return .start
        }
        return .straight
    }
}

// MARK: - Formatting Helpers

enum NavFormatter {
    static func distance(_ meters: Int) -> String {
        let clamped = max(0, meters)
        if clamped >= 1000 {
            let km = Double(clamped) / 1000.0
            return String(format: "%.1f km", km)
        }
        return "\(clamped) m"
    }

    static func speed(_ kmh: Double) -> String {
        let clamped = max(0, kmh)
        return String(format: "%.0f km/h", clamped)
    }

    static func payloadKB(_ bytes: Int) -> String {
        let kb = Double(max(0, bytes)) / 1024.0
        return String(format: "%.1f KB", kb)
    }

    static func milliseconds(_ ms: Double) -> String {
        if ms < 10 {
            return String(format: "%.1f ms", ms)
        }
        return String(format: "%.0f ms", ms)
    }

    static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}

// MARK: - Route Step & Telemetry

struct NavigationStep: Identifiable, Equatable {
    let id: UUID
    let direction: TurnDirection
    let distanceMeters: Int
    let streetName: String
    let instruction: String
    let coordinate: CLLocationCoordinate2D

    init(
        id: UUID = UUID(),
        direction: TurnDirection,
        distanceMeters: Int,
        streetName: String,
        instruction: String,
        coordinate: CLLocationCoordinate2D
    ) {
        self.id = id
        self.direction = direction
        self.distanceMeters = distanceMeters
        self.streetName = streetName
        self.instruction = instruction
        self.coordinate = coordinate
    }

    static func == (lhs: NavigationStep, rhs: NavigationStep) -> Bool {
        lhs.id == rhs.id &&
        lhs.direction == rhs.direction &&
        lhs.distanceMeters == rhs.distanceMeters &&
        lhs.streetName == rhs.streetName
    }
}

struct TelemetryStats: Equatable {
    var direction: TurnDirection = .straight
    var distanceMeters: Int = 890
    var timestamp: Date = Date()
    var mapPayloadBytes: Int = 0
    var framedPacketBytes: Int = 0
    var renderTimeMs: Double = 0
    var bleSendTimeMs: Double = 0
    var chunksSent: Int = 0
    var totalPacketsSent: Int = 0
    var lastError: String?

    var formattedTimestamp: String {
        NavFormatter.timestampFormatter.string(from: timestamp)
    }
}

// MARK: - Transport Mode & Logs

enum TransportMode: String, CaseIterable, Identifiable, Codable {
    case mock = "mock"
    case real = "real"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mock: return "MockBandTransport (Giả lập)"
        case .real: return "RealMiBandTransport (BLE thật)"
        }
    }

    var shortName: String {
        switch self {
        case .mock: return "Mock BLE"
        case .real: return "Real BLE"
        }
    }
}

enum MapQualityPreset: String, CaseIterable, Identifiable, Codable {
    case compact = "compact"     // ~4 KB target
    case balanced = "balanced"   // ~5.5 KB target
    case sharp = "sharp"         // ~7.8 KB target

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .compact: return "Siêu nhẹ (144×354)"
        case .balanced: return "Sắc nét (176×432)"
        case .sharp: return "Nét gốc 1:1 (212×520)"
        }
    }

    var targetMaxBytes: Int {
        switch self {
        case .compact: return 2_600
        case .balanced: return 4_200
        case .sharp: return 6_400
        }
    }

    var initialJPEGQuality: CGFloat {
        switch self {
        case .compact: return 0.30
        case .balanced: return 0.42
        case .sharp: return 0.56
        }
    }

    var renderSize: CGSize {
        // Exact Mi Band 10 capsule aspect ratio (212 : 520) for razor-sharp route drawing
        switch self {
        case .compact: return CGSize(width: 144, height: 354)
        case .balanced: return CGSize(width: 176, height: 432)
        case .sharp: return CGSize(width: 212, height: 520)
        }
    }
}

// MARK: - Mi Band 10 Watch Display Customization

enum BandDisplayLayout: String, CaseIterable, Identifiable, Codable {
    case fullscreen = "full"     // Gnavi full-bleed map + bottom overlay card
    case splitCard = "split"     // Top green card + bottom framed map

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fullscreen: return "Tràn màn hình (Gnavi)"
        case .splitCard: return "Thẻ trên + Bản đồ dưới"
        }
    }
}

enum BandMapTheme: String, CaseIterable, Identifiable, Codable {
    case colorfulDay = "color"   // High-contrast vivid colors (Gnavi style)
    case darkAmoled = "dark"     // Dark AMOLED night roads

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .colorfulDay: return "Sáng màu (Gnavi)"
        case .darkAmoled: return "Tối OLED"
        }
    }
}

struct BandDisplayConfig: Equatable, Codable {
    var layout: BandDisplayLayout = .fullscreen
    var mapTheme: BandMapTheme = .darkAmoled
    var showClock: Bool = true
    var showSpeed: Bool = false
    var largeText: Bool = false
    var cardAlpha: Double = 0.86
    var zoomMeters: Double = 240
    var showMapBackground: Bool = false
}

struct LogEntry: Identifiable, Equatable {
    enum Level: String {
        case info = "INFO"
        case ble = "BLE"
        case warn = "WARN"
        case error = "ERR"
    }

    let id = UUID()
    let timestamp: Date
    let level: Level
    let message: String

    var formattedTime: String {
        NavFormatter.timestampFormatter.string(from: timestamp)
    }
}
