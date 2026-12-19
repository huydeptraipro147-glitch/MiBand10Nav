import Foundation
import CryptoKit
import CoreBluetooth

/// Isolated HyperOS / MiWear cryptographic & service helper for Xiaomi Smart Band 10 (`miwear.watch.o66gl`).
/// Uses native `CryptoKit` with zero external dependencies.
enum MiWearProtocol {
    static let watchAppPackage = "com.miband10nav.watch"

    /// Service UUIDs extracted directly from iOS Mi Fitness `com.xiaomi.miwear.deviceconfig`.
    static let privServiceUUIDs: [CBUUID] = [
        CBUUID(string: "1314F006-1000-9000-7000-301291E21220"),
        CBUUID(string: "16186F05-0000-1000-8000-00807F9B34FB"),
        CBUUID(string: "16187F04-0000-1000-8000-00807F9B34FB")
    ]

    /// Parses a 32-character hexadecimal `auth_key` into a 16-byte AES-128 key.
    static func parseAuthKey(hex: String) -> Data? {
        let clean = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ":", with: "")
            .lowercased()

        guard clean.count == 32 else { return nil }

        var data = Data(capacity: 16)
        var index = clean.startIndex
        for _ in 0..<16 {
            let nextIndex = clean.index(index, offsetBy: 2)
            let byteString = clean[index..<nextIndex]
            guard let byte = UInt8(byteString, radix: 16) else { return nil }
            data.append(byte)
            index = nextIndex
        }
        return data
    }

    /// Computes HMAC-SHA256 authentication tag using the device's `auth_key`.
    static func hmacSHA256(key: Data, message: Data) -> Data {
        let symKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: symKey)
        return Data(mac)
    }

    /// Derives session subkeys from the shared secret / `auth_key` using HKDF-SHA256.
    static func deriveSessionKey(authKey: Data, salt: Data, info: String = "miwear-auth-v2") -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: authKey),
            salt: salt,
            info: Data(info.utf8),
            outputByteCount: 16
        )
    }
}
