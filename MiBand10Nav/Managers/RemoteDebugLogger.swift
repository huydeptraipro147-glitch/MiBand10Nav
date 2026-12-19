import Foundation

/// Streams live app logs & error reports to a PC listener over local Wi-Fi
/// (works like a wireless Serial Monitor for debugging real iPhone BLE sessions).
@MainActor
final class RemoteDebugLogger: ObservableObject {
    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Keys.enabled) }
    }
    @Published var serverURLString: String {
        didSet { UserDefaults.standard.set(serverURLString, forKey: Keys.url) }
    }
    @Published private(set) var lastSendStatus: String = "Chưa gửi"
    @Published private(set) var sentCount: Int = 0

    private enum Keys {
        static let enabled = "miband10nav.debug.enabled"
        static let url = "miband10nav.debug.serverURL"
    }

    private let session: URLSession

    init() {
        self.isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled)
        self.serverURLString = UserDefaults.standard.string(forKey: Keys.url) ?? "http://192.168.1.10:8765/log"

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3.0
        self.session = URLSession(configuration: config)
    }

    func send(entry: LogEntry, deviceLabel: String) {
        guard isEnabled else { return }
        postLines(["[\(entry.formattedTime)] [\(entry.level.rawValue)] (\(deviceLabel)) \(entry.message)"])
    }

    func sendSnapshot(entries: [LogEntry], deviceLabel: String, statusBadge: String) {
        var lines = [
            "=== SNAPSHOT \(NavFormatter.timestampFormatter.string(from: Date())) | \(deviceLabel) | \(statusBadge) ==="
        ]
        for entry in entries.reversed() {
            lines.append("[\(entry.formattedTime)] [\(entry.level.rawValue)] \(entry.message)")
        }
        lines.append("=== END SNAPSHOT ===")
        postLines(lines)
    }

    func testConnection(deviceLabel: String) {
        let line = "[\(NavFormatter.timestampFormatter.string(from: Date()))] [INFO] (\(deviceLabel)) TEST PING từ iPhone MiBand10Nav!"
        postLines([line])
    }

    private func postLines(_ lines: [String]) {
        let trimmed = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else {
            lastSendStatus = "URL không hợp lệ"
            return
        }

        let bodyText = lines.joined(separator: "\n") + "\n"
        guard let bodyData = bodyText.data(using: .utf8) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyData

        let session = self.session
        Task.detached(priority: .utility) {
            do {
                let (_, response) = try await session.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                await MainActor.run {
                    if (200...299).contains(code) {
                        self.sentCount += lines.count
                        self.lastSendStatus = "OK (\(NavFormatter.timestampFormatter.string(from: Date())))"
                    } else {
                        self.lastSendStatus = "HTTP \(code)"
                    }
                }
            } catch {
                await MainActor.run {
                    self.lastSendStatus = "Lỗi: \(error.localizedDescription)"
                }
            }
        }
    }
}
