import Foundation
import CryptoKit

struct XiaomiCloudDevice: Identifiable, Equatable {
    let id: String // did
    let name: String
    let model: String
    let mac: String
    let token: String // 32-char hex token / auth key
}

enum XiaomiCloudAuthError: LocalizedError {
    case invalidCredentials
    case requiresVerification(url: URL, message: String)
    case invalidResponse(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidCredentials:
            return "Tài khoản hoặc mật khẩu Xiaomi không đúng."
        case .requiresVerification(_, let message):
            return message
        case .invalidResponse(let detail):
            return "Phản hồi từ Xiaomi không hợp lệ: \(detail)"
        case .network(let detail):
            return "Lỗi mạng: \(detail)"
        }
    }
}

/// Official Xiaomi Cloud HTTPS login & device token fetcher.
/// - Connects strictly to `account.xiaomi.com` and `{region}.api.io.mi.com`.
/// - Never persists or logs user passwords.
/// - Surfaces official 2FA/CAPTCHA verification URLs to the user when required.
final class XiaomiCloudAuthService {
    static let supportedRegions: [(code: String, label: String)] = [
        ("sg", "Singapore / Việt Nam (sg)"),
        ("cn", "Trung Quốc (cn)"),
        ("de", "Châu Âu (de)"),
        ("us", "Mỹ (us)"),
        ("in", "Ấn Độ (in)"),
        ("ru", "Nga (ru)")
    ]

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral // Never cache credentials or cookies to disk
        config.timeoutIntervalForRequest = 20
        config.httpCookieStorage = HTTPCookieStorage()
        config.httpCookieAcceptPolicy = .always
        self.session = URLSession(configuration: config)
    }

    func fetchDevices(username: String, password: String, region: String) async throws -> [XiaomiCloudDevice] {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUser.isEmpty, !password.isEmpty else {
            throw XiaomiCloudAuthError.invalidCredentials
        }

        // Step 1: Retrieve `_sign` token from Xiaomi account service
        let sign = try await step1GetSign()

        // Step 2: Authenticate with MD5-hashed password (never stored or logged)
        let auth = try await step2Login(username: trimmedUser, password: password, sign: sign)

        // Step 3: Follow STS redirect to obtain `serviceToken` cookie
        let serviceToken = try await step3GetServiceToken(location: auth.location)

        // Step 4: Query user's device list in selected region
        return try await step4GetDeviceList(
            userId: auth.userId,
            ssecurity: auth.ssecurity,
            serviceToken: serviceToken,
            region: region
        )
    }

    // MARK: - Step 1: Get _sign

    private func step1GetSign() async throws -> String {
        guard let url = URL(string: "https://account.xiaomi.com/pass/serviceLogin?sid=xiaomiio&_json=true") else {
            throw XiaomiCloudAuthError.invalidResponse("URL step 1 lỗi")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Android-7.1.1-1.0.0-ONEPLUS A3010-136-APP/com.xiaomi.smarthome", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await perform(request)
        let json = try parseXiaomiJSON(data)
        guard let sign = json["_sign"] as? String, !sign.isEmpty else {
            throw XiaomiCloudAuthError.invalidResponse("Không lấy được _sign từ account.xiaomi.com")
        }
        return sign
    }

    // MARK: - Step 2: serviceLoginAuth2

    private struct LoginResult {
        let userId: String
        let ssecurity: String
        let location: String
    }

    private func step2Login(username: String, password: String, sign: String) async throws -> LoginResult {
        guard let url = URL(string: "https://account.xiaomi.com/pass/serviceLoginAuth2") else {
            throw XiaomiCloudAuthError.invalidResponse("URL step 2 lỗi")
        }

        let md5Hash = Insecure.MD5.hash(data: Data(password.utf8))
            .map { String(format: "%02X", $0) }
            .joined()

        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "sid", value: "xiaomiio"),
            URLQueryItem(name: "hash", value: md5Hash),
            URLQueryItem(name: "callback", value: "https://sts.api.io.mi.com/sts"),
            URLQueryItem(name: "qs", value: "%3Fsid%3Dxiaomiio%26_json%3Dtrue"),
            URLQueryItem(name: "user", value: username),
            URLQueryItem(name: "_sign", value: sign),
            URLQueryItem(name: "_json", value: "true")
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Android-7.1.1-1.0.0-ONEPLUS A3010-136-APP/com.xiaomi.smarthome", forHTTPHeaderField: "User-Agent")
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)

        let (data, _) = try await perform(request)
        let json = try parseXiaomiJSON(data)

        if let notificationPath = json["notificationUrl"] as? String, !notificationPath.isEmpty {
            let fullURLString = notificationPath.hasPrefix("http") ? notificationPath : "https://account.xiaomi.com\(notificationPath)"
            if let verifyURL = URL(string: fullURLString) {
                throw XiaomiCloudAuthError.requiresVerification(
                    url: verifyURL,
                    message: "Xiaomi yêu cầu xác minh 2 bước (SMS/Email). Hãy mở trang xác minh chính thức để hoàn tất."
                )
            }
        }

        if let captchaPath = json["captchaUrl"] as? String, !captchaPath.isEmpty {
            let fullURLString = captchaPath.hasPrefix("http") ? captchaPath : "https://account.xiaomi.com\(captchaPath)"
            if let captchaURL = URL(string: fullURLString) {
                throw XiaomiCloudAuthError.requiresVerification(
                    url: captchaURL,
                    message: "Xiaomi yêu cầu hoàn tất xác minh CAPTCHA trên trình duyệt chính thức trước khi thử lại."
                )
            }
        }

        guard let ssecurity = json["ssecurity"] as? String,
              let location = json["location"] as? String,
              let rawUserId = json["userId"] else {
            throw XiaomiCloudAuthError.invalidCredentials
        }

        let userId = "\(rawUserId)"
        return LoginResult(userId: userId, ssecurity: ssecurity, location: location)
    }

    // MARK: - Step 3: STS serviceToken

    private func step3GetServiceToken(location: String) async throws -> String {
        guard let url = URL(string: location) else {
            throw XiaomiCloudAuthError.invalidResponse("STS URL lỗi")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        let (_, response) = try await perform(request)
        if let http = response as? HTTPURLResponse,
           let headerFields = http.allHeaderFields as? [String: String],
           let respURL = http.url {
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: respURL)
            if let token = cookies.first(where: { $0.name == "serviceToken" })?.value {
                return token
            }
        }

        if let cookies = session.configuration.httpCookieStorage?.cookies,
           let token = cookies.first(where: { $0.name == "serviceToken" })?.value {
            return token
        }

        throw XiaomiCloudAuthError.invalidResponse("Không lấy được serviceToken từ Xiaomi STS")
    }

    // MARK: - Step 4: Device List

    private func step4GetDeviceList(
        userId: String,
        ssecurity: String,
        serviceToken: String,
        region: String
    ) async throws -> [XiaomiCloudDevice] {
        let host = region == "cn" ? "https://api.io.mi.com" : "https://\(region).api.io.mi.com"
        let uri = "/home/device_list"
        guard let url = URL(string: "\(host)/app\(uri)") else {
            throw XiaomiCloudAuthError.invalidResponse("Region URL lỗi")
        }

        let payload = "{\"getVirtualModel\":true,\"getHuamiDevices\":1,\"get_split_device\":false,\"support_smart_home\":true}"
        let nonce = generateNonce()
        let signedNonce = computeSignedNonce(ssecurity: ssecurity, nonce: nonce)
        let signature = generateSignature(uri: uri, signedNonce: signedNonce, nonce: nonce, data: payload)

        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "signature", value: signature),
            URLQueryItem(name: "_nonce", value: nonce),
            URLQueryItem(name: "data", value: payload)
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("close-conn-to-avoid-reuse", forHTTPHeaderField: "x-xiaomi-protocal-flag-cli")
        request.setValue("userId=\(userId); serviceToken=\(serviceToken); locale=vi_VN;", forHTTPHeaderField: "Cookie")
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)

        let (data, _) = try await perform(request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let list = result["list"] as? [[String: Any]] else {
            throw XiaomiCloudAuthError.invalidResponse("Không đọc được danh sách thiết bị từ máy chủ \(region).")
        }

        return list.compactMap { dict in
            guard let did = dict["did"] as? String else { return nil }
            let name = (dict["name"] as? String) ?? "Xiaomi Device"
            let model = (dict["model"] as? String) ?? ""
            let mac = (dict["mac"] as? String) ?? ""
            let token = (dict["token"] as? String) ?? ""
            return XiaomiCloudDevice(id: did, name: name, model: model, mac: mac, token: token)
        }
    }

    // MARK: - Helpers

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch {
            throw XiaomiCloudAuthError.network(error.localizedDescription)
        }
    }

    private func parseXiaomiJSON(_ data: Data) throws -> [String: Any] {
        guard var raw = String(data: data, encoding: .utf8) else {
            throw XiaomiCloudAuthError.invalidResponse("Không giải mã được UTF-8")
        }
        // Xiaomi prefixes JSON auth responses with `&&&START&&&`
        if raw.hasPrefix("&&&START&&&") {
            raw = String(raw.dropFirst("&&&START&&&".count))
        }
        guard let cleanData = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: cleanData) as? [String: Any] else {
            throw XiaomiCloudAuthError.invalidResponse("Định dạng JSON bất thường")
        }
        return json
    }

    private func generateNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let millis = Int64(Date().timeIntervalSince1970 * 1000) / 60000
        var timeBytes = millis.bigEndian
        let timeData = withUnsafeBytes(of: &timeBytes) { Data($0.suffix(4)) }
        var combined = Data(bytes)
        combined.append(timeData)
        return combined.base64EncodedString()
    }

    private func computeSignedNonce(ssecurity: String, nonce: String) -> String {
        let ssecData = Data(base64Encoded: ssecurity) ?? Data()
        let nonceData = Data(base64Encoded: nonce) ?? Data()
        var combined = Data()
        combined.append(ssecData)
        combined.append(nonceData)
        let digest = SHA256.hash(data: combined)
        return Data(digest).base64EncodedString()
    }

    private func generateSignature(uri: String, signedNonce: String, nonce: String, data: String) -> String {
        let message = "\(uri)&\(signedNonce)&\(nonce)&data=\(data)"
        let keyData = Data(base64Encoded: signedNonce) ?? Data()
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: keyData))
        return Data(mac).base64EncodedString()
    }
}
