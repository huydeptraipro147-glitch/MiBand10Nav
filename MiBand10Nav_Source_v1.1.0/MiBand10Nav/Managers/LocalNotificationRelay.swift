import Foundation
import UserNotifications

/// Mirrors turn-by-turn navigation steps as native iOS local notifications so
/// Mi Fitness / ANCS automatically displays & vibrates them on Xiaomi Mi Band 10.
/// Implements `UNUserNotificationCenterDelegate` so notifications still fire and
/// reach ANCS even while `MiBand10Nav` is active in the foreground.
@MainActor
final class LocalNotificationRelay: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private var lastNotifiedDirection: TurnDirection?
    private var lastNotifiedStreet: String = ""
    private var lastNotifiedAt: Date = .distantPast
    private var hasRequestedAuth = false

    var onLog: ((LogEntry.Level, String) -> Void)?

    override init() {
        super.init()
        center.delegate = self
    }

    func requestPermissionIfNeeded() {
        guard !hasRequestedAuth else { return }
        hasRequestedAuth = true
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            Task { @MainActor in
                if let error {
                    self.onLog?(.error, "Quyền Thông báo iOS lỗi: \(error.localizedDescription)")
                } else {
                    self.onLog?(.info, granted ? "Đã cấp quyền Thông báo iOS (ANCS sẵn sàng)." : "Chưa cấp quyền Thông báo iOS — hãy bật trong Cài đặt iPhone.")
                }
            }
        }
    }

    func sendTestNotificationNow() {
        requestPermissionIfNeeded()
        let content = UNMutableNotificationContent()
        content.title = "Rẽ phải • 250 m"
        content.body = "Vào Đường Nguyễn Huệ (Kiểm thử Mi Band 10)"
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "miband10nav.test.\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        center.add(req) { error in
            Task { @MainActor in
                if let error {
                    self.onLog?(.error, "Gửi thông báo iOS thất bại: \(error.localizedDescription)")
                } else {
                    self.onLog?(.info, "Đã bắn Thông báo iOS kiểm thử (ANCS → Mi Fitness → Mi Band 10).")
                }
            }
        }
    }

    func relayIfNeeded(packet: BandNavigationPacket, enabled: Bool) {
        guard enabled, packet.isNavigating else { return }
        requestPermissionIfNeeded()

        let now = Date()
        let changedStep = (lastNotifiedDirection != packet.direction) || (lastNotifiedStreet != packet.streetName)
        let elapsed = now.timeIntervalSince(lastNotifiedAt)

        // Notify immediately on turn/street change, or every 20s for distance updates
        guard changedStep || elapsed >= 20.0 else { return }

        lastNotifiedDirection = packet.direction
        lastNotifiedStreet = packet.streetName
        lastNotifiedAt = now

        let content = UNMutableNotificationContent()
        content.title = "\(packet.direction.shortLabel) • \(NavFormatter.distance(packet.distanceMeters))"
        content.body = packet.streetName.isEmpty
            ? packet.instruction
            : "\(packet.streetName) (\(NavFormatter.speed(packet.speedKmh)))"
        content.sound = changedStep ? .default : nil

        // Unique identifier per turn ensures iOS delivers a fresh ANCS alert to Mi Band 10
        let request = UNNotificationRequest(
            identifier: "miband10nav.turn.\(packet.sequenceNumber)",
            content: content,
            trigger: nil
        )
        center.add(request) { error in
            if let error {
                Task { @MainActor in
                    self.onLog?(.error, "Lỗi gửi thông báo iOS: \(error.localizedDescription)")
                }
            }
        }
    }

    func clear() {
        lastNotifiedDirection = nil
        lastNotifiedStreet = ""
        center.removeAllDeliveredNotifications()
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Crucial: allow banner + sound in foreground so ANCS forwards it to Mi Band 10!
        completionHandler([.banner, .sound, .list])
    }
}
