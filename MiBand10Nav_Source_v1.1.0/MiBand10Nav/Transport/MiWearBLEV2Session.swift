import Foundation
import CryptoKit
import CommonCrypto

/// Pure-Swift implementation of the Xiaomi Smart Band 10 BLE V2 Protocol
/// (ported from `miband-airmouse-main/band.py` / Gadgetbridge):
/// - `0xA5 0xA5` framing + CRC-16/ARC (`0xA001`)
/// - `PKT_SESSION` handshake (`SESSION_START`)
/// - Mutual Auth (`AUTH_NONCE` + `AUTH_CONFIRM` with `AES-128-CCM` `CompanionDevice`)
/// - Encrypted `PKT_DATA` channel (`AES-128-CTR`, `iv = key`)
/// - Minimal Protobuf wire encoder/decoder for `xiaomi.Command`
enum MiWearBLEV2 {
    static let rxCharacteristicUUID = "0000005E-0000-1000-8000-00805F9B34FB"
    static let txCharacteristicUUID = "0000005F-0000-1000-8000-00805F9B34FB"

    static let preamble = Data([0xA5, 0xA5])
    static let pktNack: UInt8 = 0
    static let pktAck: UInt8 = 1
    static let pktSession: UInt8 = 2
    static let pktData: UInt8 = 3

    static let chProtobuf: UInt8 = 1
    static let chMass: UInt8 = 2
    static let opPlain: UInt8 = 1
    static let opEncrypted: UInt8 = 2

    static let cmdAuthType: UInt32 = 1
    static let cmdAuthNonce: UInt32 = 26
    static let cmdAuthConfirm: UInt32 = 27
    static let cmdSystemType: UInt32 = 2
    static let cmdSystemDeviceInfo: UInt32 = 2
    static let cmdWatchfaceType: UInt32 = 4
    static let cmdNotificationType: UInt32 = 7
    static let cmdNotificationAdd: UInt32 = 2
    static let cmdThirdPartyRpkType: UInt32 = 20
    static let cmdRpkList: UInt32 = 0
    static let cmdRpkInfo: UInt32 = 1
    static let cmdRpkInstallStart: UInt32 = 2
    static let cmdRpkDelete: UInt32 = 3
    static let cmdRpkLaunch: UInt32 = 4
    static let cmdRpkRequestStatus: UInt32 = 6
    static let cmdRpkSyncStatus: UInt32 = 7
    static let cmdRpkSendPhoneMessage: UInt32 = 8
    static let cmdRpkWearMessage: UInt32 = 9
    static let cmdMassDataType: UInt32 = 22

    static let sessionStartPayload = Data([
        0x01, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x02,
        0x02, 0x00, 0x00, 0xFC, 0x03, 0x02, 0x00, 0x20,
        0x00, 0x04, 0x02, 0x00, 0x10, 0x27
    ])

    // MARK: - CRC-16/ARC (0xA001)

    static func crc16ARC(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    static func frame(packetType: UInt8, seq: UInt8, payload: Data) -> Data {
        var out = Data(capacity: 8 + payload.count)
        out.append(preamble)
        out.append(packetType & 0x0F)
        out.append(seq)
        let len = UInt16(clamping: payload.count)
        out.append(UInt8(len & 0xFF))
        out.append(UInt8((len >> 8) & 0xFF))
        let crc = crc16ARC(payload)
        out.append(UInt8(crc & 0xFF))
        out.append(UInt8((crc >> 8) & 0xFF))
        out.append(payload)
        return out
    }

    // MARK: - CRC-32 IEEE (zlib.crc32 compatible for CH_MASS)

    static func crc32IEEE(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xEDB8_8320
                } else {
                    crc >>= 1
                }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    // MARK: - Key Derivation (auth_keys)

    struct SessionKeys {
        let decKey: Data   // 16 bytes
        let encKey: Data   // 16 bytes
        let decNonce: Data // 4 bytes
        let encNonce: Data // 4 bytes
    }

    static func deriveAuthKeys(secret: Data, phoneNonce: Data, watchNonce: Data) -> SessionKeys {
        var combinedNonces = Data()
        combinedNonces.append(phoneNonce)
        combinedNonces.append(watchNonce)

        let baseKey = Data(HMAC<SHA256>.authenticationCode(for: secret, using: SymmetricKey(data: combinedNonces)))

        var out = Data()
        var tmp = Data()
        var counter: UInt8 = 1
        while out.count < 64 {
            var msg = Data()
            msg.append(tmp)
            msg.append(Data("miwear-auth".utf8))
            msg.append(counter)
            tmp = Data(HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: baseKey)))
            out.append(tmp)
            counter &+= 1
        }

        return SessionKeys(
            decKey: out.subdata(in: 0..<16),
            encKey: out.subdata(in: 16..<32),
            decNonce: out.subdata(in: 32..<36),
            encNonce: out.subdata(in: 36..<40)
        )
    }

    // MARK: - AES-128-CTR (CommonCrypto, iv = key)

    static func aes128CTR(key: Data, data: Data) -> Data? {
        guard key.count == kCCKeySizeAES128 else { return nil }
        var cryptor: CCCryptorRef?
        let createStatus = key.withUnsafeBytes { keyPtr in
            key.withUnsafeBytes { ivPtr in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt),
                    CCMode(kCCModeCTR),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding),
                    ivPtr.baseAddress,
                    keyPtr.baseAddress,
                    kCCKeySizeAES128,
                    nil,
                    0,
                    0,
                    CCModeOptions(kCCModeOptionCTR_BE),
                    &cryptor
                )
            }
        }
        guard createStatus == kCCSuccess, let cryptor else { return nil }
        defer { CCCryptorRelease(cryptor) }

        var output = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = output.count
        var movedBytes: size_t = 0
        let updateStatus = data.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                CCCryptorUpdate(
                    cryptor,
                    inPtr.baseAddress,
                    data.count,
                    outPtr.baseAddress,
                    outCapacity,
                    &movedBytes
                )
            }
        }
        guard updateStatus == kCCSuccess else { return nil }
        output.count = movedBytes
        return output
    }

    // MARK: - RFC 3610 AES-128-CCM (12-byte nonce, 4-byte MAC tag)

    static func aes128CCM(key: Data, nonce12: Data, plaintext: Data, macLength: Int = 4) -> Data? {
        guard key.count == kCCKeySizeAES128, nonce12.count == 12, macLength == 4 else { return nil }

        // L = 15 - 12 = 3, M = 4 -> B_0 flags = ((M-2)/2 << 3) | (L-1) = 0x0A
        var b0 = Data([0x0A])
        b0.append(nonce12)
        let len = plaintext.count
        b0.append(UInt8((len >> 16) & 0xFF))
        b0.append(UInt8((len >> 8) & 0xFF))
        b0.append(UInt8(len & 0xFF))

        guard var macBlock = aes128ECBEncryptBlock(key: key, block16: b0) else { return nil }

        // CBC-MAC over padded plaintext blocks
        var offset = 0
        while offset < plaintext.count {
            let end = min(plaintext.count, offset + 16)
            var block = Data(count: 16)
            for i in 0..<(end - offset) {
                block[i] = plaintext[offset + i] ^ macBlock[i]
            }
            for i in (end - offset)..<16 {
                block[i] = macBlock[i]
            }
            guard let nextMac = aes128ECBEncryptBlock(key: key, block16: block) else { return nil }
            macBlock = nextMac
            offset += 16
        }

        // CTR encryption of tag (counter 0) and plaintext (counter 1..)
        func counterBlock(_ counter: Int) -> Data {
            var a = Data([0x02]) // L - 1 = 2
            a.append(nonce12)
            a.append(UInt8((counter >> 16) & 0xFF))
            a.append(UInt8((counter >> 8) & 0xFF))
            a.append(UInt8(counter & 0xFF))
            return a
        }

        guard let s0 = aes128ECBEncryptBlock(key: key, block16: counterBlock(0)) else { return nil }
        var tag = Data(capacity: macLength)
        for i in 0..<macLength {
            tag.append(macBlock[i] ^ s0[i])
        }

        var ciphertext = Data(capacity: plaintext.count + macLength)
        var ctr = 1
        var pOffset = 0
        while pOffset < plaintext.count {
            guard let sBlock = aes128ECBEncryptBlock(key: key, block16: counterBlock(ctr)) else { return nil }
            let end = min(plaintext.count, pOffset + 16)
            for i in 0..<(end - pOffset) {
                ciphertext.append(plaintext[pOffset + i] ^ sBlock[i])
            }
            pOffset += 16
            ctr += 1
        }

        ciphertext.append(tag)
        return ciphertext
    }

    private static func aes128ECBEncryptBlock(key: Data, block16: Data) -> Data? {
        guard key.count == 16, block16.count == 16 else { return nil }
        var out = Data(count: 16)
        var moved: size_t = 0
        let status = key.withUnsafeBytes { keyPtr in
            block16.withUnsafeBytes { inPtr in
                out.withUnsafeMutableBytes { outPtr in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress,
                        16,
                        nil,
                        inPtr.baseAddress,
                        16,
                        outPtr.baseAddress,
                        16,
                        &moved
                    )
                }
            }
        }
        return (status == kCCSuccess && moved == 16) ? out : nil
    }
}

// MARK: - Minimal Protobuf Wire Encoder / Decoder

struct ProtoWriter {
    private(set) var data = Data()

    mutating func writeVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    mutating func writeTag(fieldNumber: Int, wireType: UInt8) {
        writeVarint(UInt64((fieldNumber << 3) | Int(wireType)))
    }

    mutating func writeUInt32(fieldNumber: Int, value: UInt32) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        writeVarint(UInt64(value))
    }

    mutating func writeFloat(fieldNumber: Int, value: Float) {
        writeTag(fieldNumber: fieldNumber, wireType: 5)
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    mutating func writeBytes(fieldNumber: Int, value: Data) {
        writeTag(fieldNumber: fieldNumber, wireType: 2)
        writeVarint(UInt64(value.count))
        data.append(value)
    }

    mutating func writeString(fieldNumber: Int, value: String) {
        writeBytes(fieldNumber: fieldNumber, value: Data(value.utf8))
    }
}

enum ProtoFieldValue {
    case varint(UInt64)
    case bytes(Data)
    case fixed32(UInt32)
    case fixed64(UInt64)
}

enum ProtoReader {
    static func parseFields(_ data: Data) -> [Int: [ProtoFieldValue]] {
        var result: [Int: [ProtoFieldValue]] = [:]
        var idx = 0

        func readVarint() -> UInt64? {
            var val: UInt64 = 0
            var shift: UInt64 = 0
            while idx < data.count {
                let b = data[idx]
                idx += 1
                val |= UInt64(b & 0x7F) << shift
                if (b & 0x80) == 0 { return val }
                shift += 7
                if shift >= 64 { return nil }
            }
            return nil
        }

        while idx < data.count {
            guard let tag = readVarint() else { break }
            let fieldNumber = Int(tag >> 3)
            let wireType = UInt8(tag & 0x07)

            switch wireType {
            case 0:
                guard let v = readVarint() else { return result }
                result[fieldNumber, default: []].append(.varint(v))
            case 1:
                guard idx + 8 <= data.count else { return result }
                let sub = data.subdata(in: idx..<(idx + 8))
                idx += 8
                let val = sub.withUnsafeBytes { $0.load(as: UInt64.self).littleEndian }
                result[fieldNumber, default: []].append(.fixed64(val))
            case 2:
                guard let len = readVarint(), idx + Int(len) <= data.count else { return result }
                let sub = data.subdata(in: idx..<(idx + Int(len)))
                idx += Int(len)
                result[fieldNumber, default: []].append(.bytes(sub))
            case 5:
                guard idx + 4 <= data.count else { return result }
                let sub = data.subdata(in: idx..<(idx + 4))
                idx += 4
                let val = sub.withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
                result[fieldNumber, default: []].append(.fixed32(val))
            default:
                return result
            }
        }
        return result
    }

    static func firstVarint(_ fields: [Int: [ProtoFieldValue]], _ key: Int) -> UInt64? {
        guard case .varint(let v)? = fields[key]?.first else { return nil }
        return v
    }

    static func firstBytes(_ fields: [Int: [ProtoFieldValue]], _ key: Int) -> Data? {
        guard case .bytes(let d)? = fields[key]?.first else { return nil }
        return d
    }

    static func firstString(_ fields: [Int: [ProtoFieldValue]], _ key: Int) -> String? {
        guard let d = firstBytes(fields, key) else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

struct XiaomiRpkAppInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let sha: Data
    let versionCode: UInt32

    init(id: String, name: String, sha: Data = Data(), versionCode: UInt32 = 0) {
        self.id = id
        self.name = name
        self.sha = sha
        self.versionCode = versionCode
    }
}

// MARK: - BLE V2 Session State Machine

@MainActor
final class MiWearBLEV2Session {
    enum State: Equatable {
        case idle
        case handshaking
        case authenticated(model: String?, firmware: String?)
        case failed(String)

        var isAuthenticated: Bool {
            if case .authenticated = self { return true }
            return false
        }
    }

    private(set) var state: State = .idle
    private var secret16: Data
    private var phoneNonce: Data
    private var keys: MiWearBLEV2.SessionKeys?
    private var nonceOK = false
    private var sentAuthNonce = false
    private var sentAuthConfirm = false
    private var seq: UInt8 = 0
    private var rxBuffer = Data()
    private var keepaliveTask: Task<Void, Never>?
    private var rpkProbeTask: Task<Void, Never>?

    private enum RpkUploadStage: Equatable {
        case idle
        case waitingInstallStart
        case waitingUploadAck(uploadType: UInt32)
        case uploadingChunks
    }

    // Pending RPK upload state
    private var pendingRpkData: Data?
    private var pendingRpkId: String?
    private var pendingRpkStage: RpkUploadStage = .idle
    private var rpkFlowTask: Task<Void, Never>?

    // WatchApp Interconnect / AppLink state (Command type=20)
    private var appFingerprints: [String: Data] = [:]
    private var announcedPackages: Set<String> = []
    private var watchAppOnlinePackages: Set<String> = []
    private var autoLaunchedPackages: Set<String> = []
    private var pendingLaunchPackage: String?
    private var interconnectMapTask: Task<Void, Never>?
    private var isSendingInterconnectMap = false
    private var lastMapPushedAt: Date = .distantPast
    private var lastMapDirection: TurnDirection?
    private var lastSentMapSeq: Int = -1
    private var lastSentMapChunks: [String] = []

    var isDefaultWatchAppReady: Bool {
        guard let fp = appFingerprints[MiWearProtocol.watchAppPackage] else { return false }
        return !fp.isEmpty
    }

    var onSendRaw: ((Data) -> Void)?
    var onLog: ((LogEntry.Level, String) -> Void)?
    var onStateChange: ((State) -> Void)?
    var onRpkListReceived: (([XiaomiRpkAppInfo]) -> Void)?
    var onRpkInstallProgress: ((String) -> Void)?
    var onWatchAppBecameOnline: ((String) -> Void)?

    init(authKey16: Data) {
        self.secret16 = authKey16
        self.phoneNonce = Self.randomBytes(16)
    }

    func updateAuthKey(_ authKey16: Data) {
        self.secret16 = authKey16
    }

    func startSession() {
        stopKeepalive()
        rxBuffer.removeAll()
        seq = 0
        nonceOK = false
        sentAuthNonce = false
        sentAuthConfirm = false
        keys = nil
        appFingerprints.removeAll()
        announcedPackages.removeAll()
        watchAppOnlinePackages.removeAll()
        autoLaunchedPackages.removeAll()
        pendingLaunchPackage = nil
        isSendingInterconnectMap = false
        lastMapPushedAt = .distantPast
        lastMapDirection = nil
        phoneNonce = Self.randomBytes(16)
        state = .handshaking
        onStateChange?(state)
        onLog?(.ble, "BLE V2: Gửi SESSION_START (0xA5A5)...")
        onSendRaw?(MiWearBLEV2.frame(packetType: MiWearBLEV2.pktSession, seq: 0, payload: MiWearBLEV2.sessionStartPayload))
    }

    func stopKeepalive() {
        keepaliveTask?.cancel()
        keepaliveTask = nil
        rpkProbeTask?.cancel()
        rpkProbeTask = nil
        rpkFlowTask?.cancel()
        rpkFlowTask = nil
        interconnectMapTask?.cancel()
        interconnectMapTask = nil
        isSendingInterconnectMap = false
    }

    private func startKeepalive() {
        stopKeepalive()
        keepaliveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                guard !Task.isCancelled, let self, self.state.isAuthenticated else { break }
                self.sendCommand(type: MiWearBLEV2.cmdSystemType, subtype: MiWearBLEV2.cmdSystemDeviceInfo)
            }
        }
    }

    func handleIncomingBytes(_ chunk: Data) {
        rxBuffer.append(chunk)

        while true {
            guard let range = rxBuffer.range(of: MiWearBLEV2.preamble) else {
                rxBuffer.removeAll()
                return
            }
            if range.lowerBound > 0 {
                rxBuffer.removeSubrange(0..<range.lowerBound)
            }
            guard rxBuffer.count >= 8 else { return }

            let pktType = rxBuffer[2] & 0x0F
            let pktSeq = rxBuffer[3]
            let length = Int(rxBuffer[4]) | (Int(rxBuffer[5]) << 8)
            let checksum = UInt16(rxBuffer[6]) | (UInt16(rxBuffer[7]) << 8)

            guard rxBuffer.count >= 8 + length else { return }
            let payload = rxBuffer.subdata(in: 8..<(8 + length))
            rxBuffer.removeSubrange(0..<(8 + length))

            guard MiWearBLEV2.crc16ARC(payload) == checksum else {
                onLog?(.warn, "BLE V2: Bỏ qua gói sai CRC-16/ARC.")
                continue
            }

            handlePacket(type: pktType, pktSeq: pktSeq, payload: payload)
        }
    }

    func sendCommand(type: UInt32, subtype: UInt32, bodyBuilder: ((inout ProtoWriter) -> Void)? = nil) {
        var cmdWriter = ProtoWriter()
        cmdWriter.writeUInt32(fieldNumber: 1, value: type)
        cmdWriter.writeUInt32(fieldNumber: 2, value: subtype)
        bodyBuilder?(&cmdWriter)

        let plain = cmdWriter.data
        let payload: Data
        if type == MiWearBLEV2.cmdAuthType {
            var p = Data([MiWearBLEV2.chProtobuf, MiWearBLEV2.opPlain])
            p.append(plain)
            payload = p
        } else {
            guard let encKey = keys?.encKey,
                  let encrypted = MiWearBLEV2.aes128CTR(key: encKey, data: plain) else {
                onLog?(.error, "BLE V2: Chưa có encKey để mã hóa lệnh type=\(type).")
                return
            }
            var p = Data([MiWearBLEV2.chProtobuf, MiWearBLEV2.opEncrypted])
            p.append(encrypted)
            payload = p
        }

        let framed = MiWearBLEV2.frame(packetType: MiWearBLEV2.pktData, seq: seq, payload: payload)
        seq &+= 1
        onSendRaw?(framed)
    }

    private func handlePacket(type: UInt8, pktSeq: UInt8, payload: Data) {
        if type == MiWearBLEV2.pktNack {
            onLog?(.warn, "BLE V2 NACK: vòng chờ gói seq=\(pktSeq), mình đang ở seq=\(seq)")
            return
        }

        if type == MiWearBLEV2.pktSession {
            guard !sentAuthNonce else { return }
            sentAuthNonce = true
            onLog?(.ble, "BLE V2: Nhận PKT_SESSION, gửi AUTH_NONCE...")
            sendAuthNonce()
            return
        }

        guard type == MiWearBLEV2.pktData, payload.count >= 2 else { return }
        // Send ACK immediately
        onSendRaw?(MiWearBLEV2.frame(packetType: MiWearBLEV2.pktAck, seq: pktSeq, payload: Data()))

        let channel = payload[0] & 0x0F
        let opcode = payload[1]
        var body = payload.subdata(in: 2..<payload.count)

        if opcode == MiWearBLEV2.opEncrypted {
            guard let decKey = keys?.decKey,
                  let decrypted = MiWearBLEV2.aes128CTR(key: decKey, data: body) else {
                onLog?(.warn, "BLE V2: Nhận gói mã hóa trước khi có decKey.")
                return
            }
            body = decrypted
        } else if state.isAuthenticated && channel == MiWearBLEV2.chProtobuf {
            // Ignore unencrypted auth keepalive/status packets after handshake
            return
        }

        guard channel == MiWearBLEV2.chProtobuf else {
            let hexHead = body.prefix(24).map { String(format: "%02x", $0) }.joined()
            onLog?(.ble, "BLE V2 RX ch=\(channel) op=\(opcode) len=\(body.count) B head=\(hexHead)")
            return
        }
        let fields = ProtoReader.parseFields(body)
        guard let cmdType = ProtoReader.firstVarint(fields, 1) else { return }
        let subtype = ProtoReader.firstVarint(fields, 2) ?? 0

        if cmdType == UInt64(MiWearBLEV2.cmdAuthType) {
            handleAuthCommand(subtype: UInt32(subtype), fields: fields)
        } else if cmdType == UInt64(MiWearBLEV2.cmdSystemType), subtype == UInt64(MiWearBLEV2.cmdSystemDeviceInfo) {
            handleDeviceInfoResponse(fields: fields)
        } else if cmdType == UInt64(MiWearBLEV2.cmdWatchfaceType) {
            handleWatchfaceResponse(subtype: UInt32(subtype), fields: fields)
        } else if cmdType == UInt64(MiWearBLEV2.cmdThirdPartyRpkType) {
            handleRpkResponse(subtype: UInt32(subtype), fields: fields)
        } else if cmdType == UInt64(MiWearBLEV2.cmdMassDataType) {
            handleMassDataResponse(subtype: UInt32(subtype), fields: fields)
        } else {
            let status = ProtoReader.firstVarint(fields, 100)
            onLog?(.ble, "BLE V2 RX cmd type=\(cmdType) subtype=\(subtype) status=\(status.map(String.init) ?? "-") fields=\(fields.keys.sorted())")
        }
    }

    // MARK: - Direct BLE V2 Navigation Notification (XiaomiNotificationService)

    func sendNavigationNotification(packet: BandNavigationPacket) {
        guard state.isAuthenticated else { return }

        let title = "\(packet.direction.shortLabel) • \(NavFormatter.distance(packet.distanceMeters))"
        let body = packet.streetName.isEmpty
            ? packet.instruction
            : "\(packet.streetName) (\(NavFormatter.speed(packet.speedKmh)))"
        let timestamp = NavFormatter.timestampFormatter.string(from: packet.timestamp)

        sendCommand(type: MiWearBLEV2.cmdNotificationType, subtype: MiWearBLEV2.cmdNotificationAdd) { cmd in
            var n3 = ProtoWriter()
            n3.writeString(fieldNumber: 1, value: "com.miband10nav.companion")
            n3.writeString(fieldNumber: 2, value: "Mi Band 10 Nav")
            n3.writeString(fieldNumber: 3, value: title)
            n3.writeString(fieldNumber: 5, value: body)
            n3.writeString(fieldNumber: 6, value: timestamp)
            n3.writeUInt32(fieldNumber: 7, value: UInt32(packet.sequenceNumber))
            n3.writeString(fieldNumber: 12, value: "nav_\(packet.sequenceNumber)")

            var n2 = ProtoWriter()
            n2.writeBytes(fieldNumber: 1, value: n3.data)

            var notification = ProtoWriter()
            notification.writeBytes(fieldNumber: 3, value: n2.data)
            cmd.writeBytes(fieldNumber: 9, value: notification.data)
        }
    }

    // MARK: - Capability Probe (Watchface type=4 & RPK type=20)

    func runWatchfaceAndRpkProbe() {
        guard state.isAuthenticated else {
            onLog?(.warn, "Cần xác thực BLE V2 xong trước khi dò Watchface & RPK.")
            return
        }
        onLog?(.ble, "PROBE: Đang dò Watchface (type=4) & RPK (type=20) trên Mi Band 10...")
        Task { @MainActor [weak self] in
            guard let self else { return }
            // 1. WatchfaceList probes (empty cmd, subtype 0 & 1)
            self.sendCommand(type: MiWearBLEV2.cmdWatchfaceType, subtype: 0)
            try? await Task.sleep(nanoseconds: 250_000_000)
            self.sendCommand(type: MiWearBLEV2.cmdWatchfaceType, subtype: 1)
            try? await Task.sleep(nanoseconds: 250_000_000)

            // 2. RpkList probes (type 20 subtypes 0, 1 empty)
            self.sendCommand(type: MiWearBLEV2.cmdThirdPartyRpkType, subtype: 0)
            try? await Task.sleep(nanoseconds: 250_000_000)
            self.sendCommand(type: MiWearBLEV2.cmdThirdPartyRpkType, subtype: 1)
        }
    }

    private func handleWatchfaceResponse(subtype: UInt32, fields: [Int: [ProtoFieldValue]]) {
        let status = ProtoReader.firstVarint(fields, 100)
        guard let wfData = ProtoReader.firstBytes(fields, 6) else {
            onLog?(.ble, "Watchface RX subtype=\(subtype) status=\(status.map(String.init) ?? "-")")
            return
        }
        let wfFields = ProtoReader.parseFields(wfData)
        if let listData = ProtoReader.firstBytes(wfFields, 1) {
            let listFields = ProtoReader.parseFields(listData)
            let faces = (listFields[1] ?? []).compactMap { val -> String? in
                guard case .bytes(let itemData) = val else { return nil }
                let f = ProtoReader.parseFields(itemData)
                let id = ProtoReader.firstString(f, 1) ?? "?"
                let name = ProtoReader.firstString(f, 2) ?? id
                let active = (ProtoReader.firstVarint(f, 3) ?? 0) != 0
                return "\(name)[\(id)]\(active ? "*" : "")"
            }
            onLog?(.info, "WatchfaceList (\(faces.count)): \(faces.joined(separator: ", "))")
        } else {
            onLog?(.ble, "Watchface RX subtype=\(subtype) fields=\(wfFields.keys.sorted())")
        }
    }

    // MARK: - RPK List & Install (wear_thirdparty_app + wear_mass)

    func requestRpkList() {
        guard state.isAuthenticated else {
            onLog?(.warn, "Chưa xác thực BLE V2 xong để đọc danh sách .rpk.")
            return
        }
        onRpkInstallProgress?("Đang đọc danh sách .rpk trên Band 10...")
        onLog?(.ble, "Đang hỏi danh sách .rpk (type=20, subtype=0) trên Mi Band 10...")

        rpkProbeTask?.cancel()
        rpkProbeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self else { return }
            let msg = "Band 10 không phản hồi danh sách .rpk sau 4s."
            self.onLog?(.warn, msg)
            self.onRpkInstallProgress?(msg)
        }

        // Band 10 expects an empty Command(type: 20, subtype: 0) for rpkList
        sendCommand(type: MiWearBLEV2.cmdThirdPartyRpkType, subtype: 0)
    }

    func startRpkInstall(appId: String, rpkData: Data) {
        guard state.isAuthenticated else {
            onRpkInstallProgress?("Chưa xác thực BLE V2 với Mi Band 10.")
            return
        }
        guard !rpkData.isEmpty else {
            onRpkInstallProgress?("File .rpk trống.")
            return
        }

        rpkFlowTask?.cancel()
        pendingRpkData = rpkData
        pendingRpkId = appId
        pendingRpkStage = .waitingInstallStart
        onRpkInstallProgress?("Đang khởi tạo cài \(appId) (\(rpkData.count) B)...")
        onLog?(.ble, "RPK: Đánh thức RPK service (type=20, sub=0) rồi gửi rpkInfo (id=\(appId), unknown2=3, size=\(rpkData.count))...")

        rpkFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // 0. Warm-up rpkList so Band 10 RPK service activates before install request
            self.sendCommand(type: MiWearBLEV2.cmdThirdPartyRpkType, subtype: 0)
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, self.pendingRpkStage == .waitingInstallStart else { return }

            // 1. rpkInfo (type=20, subtype=1, Rpk.field2: id, unknown2=3, size)
            self.sendCommand(type: MiWearBLEV2.cmdThirdPartyRpkType, subtype: 1) { cmd in
                var infoMsg = ProtoWriter()
                infoMsg.writeString(fieldNumber: 1, value: appId)
                infoMsg.writeUInt32(fieldNumber: 2, value: 3) // unknown2 MUST be 3 per Vela-v5 protocol
                infoMsg.writeUInt32(fieldNumber: 3, value: UInt32(clamping: rpkData.count))
                var rpk = ProtoWriter()
                rpk.writeBytes(fieldNumber: 2, value: infoMsg.data)
                cmd.writeBytes(fieldNumber: 22, value: rpk.data)
            }

            // Watch replies with rpkInstallStart(cmd=0) -> handled immediately in handleRpkResponse.
            // Fallback after 3.0s only if Band 10 never sent rpkInstallStart explicitly.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, self.pendingRpkStage == .waitingInstallStart else { return }
            self.onLog?(.warn, "RPK: Chờ quá 3s chưa thấy rpkInstallStart; thử gửi DataUploadRequest (type=64)...")
            self.sendRpkDataUploadRequest(uploadType: 64)
        }
    }

    private func sendRpkDataUploadRequest(uploadType: UInt32) {
        guard let rpkData = pendingRpkData else { return }
        pendingRpkStage = .waitingUploadAck(uploadType: uploadType)
        let md5 = Data(Insecure.MD5.hash(data: rpkData))
        let md5Hex = md5.map { String(format: "%02x", $0) }.joined()
        onLog?(.ble, "RPK: Gửi DataUploadRequest (type=22, sub=0, uploadType=\(uploadType), size=\(rpkData.count), md5=\(md5Hex))...")

        sendCommand(type: MiWearBLEV2.cmdMassDataType, subtype: 0) { cmd in
            var req = ProtoWriter()
            req.writeUInt32(fieldNumber: 1, value: uploadType) // 64 (0x40) for Vela RPK
            req.writeBytes(fieldNumber: 2, value: md5)
            req.writeUInt32(fieldNumber: 3, value: UInt32(clamping: rpkData.count))
            var upload = ProtoWriter()
            upload.writeBytes(fieldNumber: 1, value: req.data)
            cmd.writeBytes(fieldNumber: 24, value: upload.data)
        }
    }

    private func handleRpkResponse(subtype: UInt32, fields: [Int: [ProtoFieldValue]]) {
        rpkProbeTask?.cancel()
        rpkProbeTask = nil
        let status = ProtoReader.firstVarint(fields, 100)
        onLog?(.ble, "RPK RX subtype=\(subtype) status=\(status.map(String.init) ?? "-") fields=\(fields.keys.sorted())")

        guard let rpkData = ProtoReader.firstBytes(fields, 22) else { return }
        let rpkFields = ProtoReader.parseFields(rpkData)
        onLog?(.ble, "RPK RX body keys=\(rpkFields.keys.sorted())")

        // 1. RpkList (20/0 response) -> learn package fingerprint (SHA) and announce phone online
        if let listData = ProtoReader.firstBytes(rpkFields, 1) {
            let listFields = ProtoReader.parseFields(listData)
            let items = (listFields[1] ?? []).compactMap { val -> XiaomiRpkAppInfo? in
                guard case .bytes(let itemData) = val else { return nil }
                let itemFields = ProtoReader.parseFields(itemData)
                let id = ProtoReader.firstString(itemFields, 1) ?? "?"
                let sha = ProtoReader.firstBytes(itemFields, 2) ?? Data()
                let versionCode = UInt32(ProtoReader.firstVarint(itemFields, 3) ?? 0)
                let name = ProtoReader.firstString(itemFields, 5) ?? id
                if !id.isEmpty, !sha.isEmpty {
                    self.appFingerprints[id] = sha
                }
                return XiaomiRpkAppInfo(id: id, name: name, sha: sha, versionCode: versionCode)
            }
            let summary = items.map { "\($0.name)[\($0.id) v\($0.versionCode)]" }.joined(separator: ", ")
            onLog?(.info, "Đã đọc danh sách .rpk trên Band 10 (\(items.count)): \(summary)")
            if pendingRpkStage == .idle {
                onRpkInstallProgress?("Có \(items.count) app: \(summary)")
            }
            onRpkListReceived?(items)

            if let targetItem = items.first(where: { $0.id == MiWearProtocol.watchAppPackage }), !targetItem.sha.isEmpty {
                onLog?(.info, "AppLink: Đã lấy fingerprint \(targetItem.id) (\(targetItem.sha.count) B) -> gửi 20/7 CONNECTED")
                syncPhoneAppStatus(packageName: targetItem.id, fingerprint: targetItem.sha, connected: true)
                if pendingLaunchPackage == targetItem.id {
                    pendingLaunchPackage = nil
                    launchRpkApp(packageName: targetItem.id)
                }
            }
        }

        // 2. RpkInfo echo (20/1)
        if let infoData = ProtoReader.firstBytes(rpkFields, 2) {
            let infoFields = ProtoReader.parseFields(infoData)
            let id = ProtoReader.firstString(infoFields, 1) ?? "-"
            let u2 = ProtoReader.firstVarint(infoFields, 2).map(String.init) ?? "-"
            let sz = ProtoReader.firstVarint(infoFields, 3).map(String.init) ?? "-"
            onLog?(.ble, "RPK RX rpkInfo id=\(id) unknown2=\(u2) size=\(sz)")
        }

        // 3. RpkInstallStart (20/2)
        if let startData = ProtoReader.firstBytes(rpkFields, 3) {
            let startFields = ProtoReader.parseFields(startData)
            let cmd = ProtoReader.firstVarint(startFields, 1)
            onLog?(.ble, "RPK RX rpkInstallStart cmd=\(cmd.map(String.init) ?? "-")")

            if pendingRpkStage == .waitingInstallStart, let cmd {
                rpkFlowTask?.cancel()
                rpkFlowTask = nil
                if cmd == 0 {
                    onLog?(.info, "RPK: Band đã duyệt cài đặt (cmd=0)! Đẩy DataUploadRequest ngay...")
                    onRpkInstallProgress?("Band đã duyệt cài đặt, đang xin cấp phát bộ nhớ...")
                    sendRpkDataUploadRequest(uploadType: 64)
                } else {
                    pendingRpkStage = .idle
                    pendingRpkData = nil
                    let err = "Band từ chối cài .rpk (rpkInstallStart cmd=\(cmd))."
                    onLog?(.error, err)
                    onRpkInstallProgress?(err)
                }
            }
        }

        // 4. Band requests PhoneAppStatus (subtype 6, field 5 = BasicInfo) when .rpk opens interconnect
        if let basicData = ProtoReader.firstBytes(rpkFields, 5) {
            let basicFields = ProtoReader.parseFields(basicData)
            let pkg = ProtoReader.firstString(basicFields, 1) ?? ""
            let fp = ProtoReader.firstBytes(basicFields, 2) ?? Data()
            if !pkg.isEmpty {
                if !fp.isEmpty {
                    appFingerprints[pkg] = fp
                }
                watchAppOnlinePackages.insert(pkg)
                let resolvedFp = fp.isEmpty ? (appFingerprints[pkg] ?? Data()) : fp
                onLog?(.info, "AppLink: WatchApp [\(pkg)] vừa mở interconnect -> gửi 20/7 CONNECTED!")
                syncPhoneAppStatus(packageName: pkg, fingerprint: resolvedFp, connected: true)
                onWatchAppBecameOnline?(pkg)
            }
        }

        // 5. WatchApp sends interconnect message to Phone (subtype 9, field 9 = MessageContent)
        if let msgData = ProtoReader.firstBytes(rpkFields, 9) {
            let msgFields = ProtoReader.parseFields(msgData)
            var pkg = MiWearProtocol.watchAppPackage
            var fp = appFingerprints[pkg] ?? Data()
            if let basicData = ProtoReader.firstBytes(msgFields, 1) {
                let basicFields = ProtoReader.parseFields(basicData)
                if let p = ProtoReader.firstString(basicFields, 1), !p.isEmpty {
                    pkg = p
                }
                if let f = ProtoReader.firstBytes(basicFields, 2), !f.isEmpty {
                    fp = f
                    appFingerprints[pkg] = f
                }
            }
            let content = ProtoReader.firstBytes(msgFields, 2) ?? Data()
            let text = String(data: content, encoding: .utf8) ?? "\(content.count) B"
            watchAppOnlinePackages.insert(pkg)
            onLog?(.info, "AppLink RX [\(pkg)]: \(text)")
            if !announcedPackages.contains(pkg), !fp.isEmpty {
                syncPhoneAppStatus(packageName: pkg, fingerprint: fp, connected: true)
            }
            if text.contains("\"hello\"") {
                onWatchAppBecameOnline?(pkg)
            } else if text.contains("\"map_miss\""),
                      let obj = try? JSONSerialization.jsonObject(with: content) as? [String: Any],
                      let reqSeq = obj["seq"] as? Int,
                      let miss = obj["miss"] as? [Int] {
                resendMissingMapChunks(packageName: pkg, seqNum: reqSeq, indices: miss)
            }
        }
    }

    // MARK: - AppLink Control: SyncPhoneAppStatus (20/7), LaunchApp (20/4), SendPhoneMessage (20/8)

    func syncPhoneAppStatus(packageName: String, fingerprint: Data, connected: Bool = true) {
        guard state.isAuthenticated, !packageName.isEmpty else { return }
        sendCommand(type: MiWearBLEV2.cmdThirdPartyRpkType, subtype: MiWearBLEV2.cmdRpkSyncStatus) { cmd in
            var basic = ProtoWriter()
            basic.writeString(fieldNumber: 1, value: packageName)
            basic.writeBytes(fieldNumber: 2, value: fingerprint)

            var phoneStatus = ProtoWriter()
            phoneStatus.writeBytes(fieldNumber: 1, value: basic.data)
            phoneStatus.writeUInt32(fieldNumber: 2, value: connected ? 1 : 2)

            var rpk = ProtoWriter()
            rpk.writeBytes(fieldNumber: 8, value: phoneStatus.data)
            cmd.writeBytes(fieldNumber: 22, value: rpk.data)
        }
        if connected {
            announcedPackages.insert(packageName)
        } else {
            announcedPackages.remove(packageName)
        }
    }

    @discardableResult
    func launchRpkApp(packageName: String = MiWearProtocol.watchAppPackage, uri: String = "") -> Bool {
        guard state.isAuthenticated else {
            onLog?(.warn, "AppLink: Cần xác thực BLE V2 xong trước khi mở \(packageName).")
            return false
        }
        guard let fp = appFingerprints[packageName], !fp.isEmpty else {
            pendingLaunchPackage = packageName
            onLog?(.info, "AppLink: Chưa có fingerprint cho \(packageName) — đang đọc danh sách .rpk để tự mở...")
            requestRpkList()
            return false
        }

        if !announcedPackages.contains(packageName) {
            syncPhoneAppStatus(packageName: packageName, fingerprint: fp, connected: true)
        }

        sendCommand(type: MiWearBLEV2.cmdThirdPartyRpkType, subtype: MiWearBLEV2.cmdRpkLaunch) { cmd in
            var basic = ProtoWriter()
            basic.writeString(fieldNumber: 1, value: packageName)
            basic.writeBytes(fieldNumber: 2, value: fp)

            var launchInfo = ProtoWriter()
            launchInfo.writeBytes(fieldNumber: 1, value: basic.data)
            launchInfo.writeString(fieldNumber: 2, value: uri)

            var rpk = ProtoWriter()
            rpk.writeBytes(fieldNumber: 6, value: launchInfo.data)
            cmd.writeBytes(fieldNumber: 22, value: rpk.data)
        }
        autoLaunchedPackages.insert(packageName)
        onLog?(.info, "AppLink: Đã gửi lệnh MỞ \(packageName) (20/4 LaunchApp) lên Band 10!")
        return true
    }

    func sendPhoneMessage(packageName: String = MiWearProtocol.watchAppPackage, jsonData: Data) -> Bool {
        guard state.isAuthenticated, let fp = appFingerprints[packageName], !fp.isEmpty else {
            return false
        }
        if !announcedPackages.contains(packageName) {
            syncPhoneAppStatus(packageName: packageName, fingerprint: fp, connected: true)
        }

        sendCommand(type: MiWearBLEV2.cmdThirdPartyRpkType, subtype: MiWearBLEV2.cmdRpkSendPhoneMessage) { cmd in
            var basic = ProtoWriter()
            basic.writeString(fieldNumber: 1, value: packageName)
            basic.writeBytes(fieldNumber: 2, value: fp)

            var msgContent = ProtoWriter()
            msgContent.writeBytes(fieldNumber: 1, value: basic.data)
            msgContent.writeBytes(fieldNumber: 2, value: jsonData)

            var rpk = ProtoWriter()
            rpk.writeBytes(fieldNumber: 9, value: msgContent.data)
            cmd.writeBytes(fieldNumber: 22, value: rpk.data)
        }
        return true
    }

    func resetNavigationLaunchState() {
        autoLaunchedPackages.remove(MiWearProtocol.watchAppPackage)
        lastMapPushedAt = .distantPast
    }

    func sendWatchDisplayConfig(_ config: BandDisplayConfig) {
        let pkg = MiWearProtocol.watchAppPackage
        guard state.isAuthenticated, appFingerprints[pkg] != nil else { return }
        let cfgObj: [String: Any] = [
            "t": "cfg",
            "lay": config.layout.rawValue,
            "clk": config.showClock ? 1 : 0,
            "spd": config.showSpeed ? 1 : 0,
            "big": config.largeText ? 1 : 0,
            "op": Int((config.cardAlpha * 100).rounded())
        ]
        if let data = try? JSONSerialization.data(withJSONObject: cfgObj) {
            _ = sendPhoneMessage(packageName: pkg, jsonData: data)
            onLog?(.ble, "AppLink TX cfg: layout=\(config.layout.rawValue) clock=\(config.showClock) speed=\(config.showSpeed) large=\(config.largeText)")
        }
    }

    @discardableResult
    func sendNavigationToWatchApp(
        packet: BandNavigationPacket,
        autoLaunch: Bool = true,
        displayConfig: BandDisplayConfig? = nil,
        forceMap: Bool = false
    ) -> Bool {
        let pkg = MiWearProtocol.watchAppPackage
        guard state.isAuthenticated, let fp = appFingerprints[pkg], !fp.isEmpty else {
            return false
        }

        var didLaunchNow = false
        if autoLaunch && packet.isNavigating && !autoLaunchedPackages.contains(pkg) {
            didLaunchNow = launchRpkApp(packageName: pkg)
        } else if !announcedPackages.contains(pkg) {
            syncPhoneAppStatus(packageName: pkg, fingerprint: fp, connected: true)
        }

        let streetText = packet.streetName.isEmpty ? packet.instruction : packet.streetName
        let clockText = Self.clockFormatter.string(from: packet.timestamp)
        let cfg = displayConfig ?? BandDisplayConfig()
        let navObj: [String: Any] = [
            "t": "nav",
            "seq": packet.sequenceNumber,
            "dir": Int(packet.direction.rawValue),
            "dist": packet.distanceMeters,
            "st": streetText,
            "spd": Int(packet.speedKmh.rounded()),
            "hdg": Int(packet.heading.rounded()) % 360,
            "clk": clockText,
            "nav": packet.isNavigating ? 1 : 0,
            "lay": cfg.layout.rawValue,
            "sc": cfg.showClock ? 1 : 0,
            "ss": cfg.showSpeed ? 1 : 0,
            "big": cfg.largeText ? 1 : 0,
            "op": Int((cfg.cardAlpha * 100).rounded())
        ]
        if let navData = try? JSONSerialization.data(withJSONObject: navObj) {
            _ = sendPhoneMessage(packageName: pkg, jsonData: navData)
        }

        let now = Date()
        let mapElapsed = now.timeIntervalSince(lastMapPushedAt)
        let directionChanged = (lastMapDirection != packet.direction)
        let shouldPushMap = forceMap || didLaunchNow || directionChanged || mapElapsed >= 0.85

        guard shouldPushMap, !packet.miniMapBytes.isEmpty else {
            return true
        }
        if isSendingInterconnectMap {
            guard forceMap else { return true }
            interconnectMapTask?.cancel()
            isSendingInterconnectMap = false
        }

        let b64 = packet.miniMapBytes.base64EncodedString()
        let chunkLen = 780
        var chunks: [String] = []
        var idx = b64.startIndex
        while idx < b64.endIndex {
            let next = b64.index(idx, offsetBy: chunkLen, limitedBy: b64.endIndex) ?? b64.endIndex
            chunks.append(String(b64[idx..<next]))
            idx = next
        }
        guard !chunks.isEmpty else { return true }

        lastMapPushedAt = now
        lastMapDirection = packet.direction
        lastSentMapSeq = Int(packet.sequenceNumber)
        lastSentMapChunks = chunks
        isSendingInterconnectMap = true
        let seqNum = Int(packet.sequenceNumber)
        let total = chunks.count
        let initialDelayNs: UInt64 = didLaunchNow ? 900_000_000 : 40_000_000

        interconnectMapTask?.cancel()
        interconnectMapTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isSendingInterconnectMap = false }

            try? await Task.sleep(nanoseconds: initialDelayNs)
            guard !Task.isCancelled, self.state.isAuthenticated else { return }

            if didLaunchNow {
                if let displayConfig {
                    self.sendWatchDisplayConfig(displayConfig)
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
                if let navData = try? JSONSerialization.data(withJSONObject: navObj) {
                    _ = self.sendPhoneMessage(packageName: pkg, jsonData: navData)
                }
                try? await Task.sleep(nanoseconds: 85_000_000)
            }

            for (i, part) in chunks.enumerated() {
                guard !Task.isCancelled, self.state.isAuthenticated else { return }
                let mapObj: [String: Any] = [
                    "t": "map",
                    "seq": seqNum,
                    "i": i,
                    "n": total,
                    "d": part
                ]
                if let chunkData = try? JSONSerialization.data(withJSONObject: mapObj) {
                    _ = self.sendPhoneMessage(packageName: pkg, jsonData: chunkData)
                }
                try? await Task.sleep(nanoseconds: 65_000_000)
            }
            self.onLog?(.ble, "AppLink TX #\(seqNum): Đã đẩy \(packet.miniMapBytes.count) B PNG (\(total) gói JSON) vào \(pkg).")
        }
        return true
    }

    private func resendMissingMapChunks(packageName: String, seqNum: Int, indices: [Int]) {
        guard seqNum == lastSentMapSeq, !lastSentMapChunks.isEmpty else { return }
        let total = lastSentMapChunks.count
        let valid = indices.filter { $0 >= 0 && $0 < total }
        guard !valid.isEmpty else { return }

        onLog?(.warn, "AppLink: Band xin gửi lại \(valid.count) mảnh PNG bị rơi cho #\(seqNum): \(valid)")
        Task { @MainActor [weak self] in
            guard let self else { return }
            for i in valid {
                guard self.state.isAuthenticated else { return }
                let mapObj: [String: Any] = [
                    "t": "map",
                    "seq": seqNum,
                    "i": i,
                    "n": total,
                    "d": self.lastSentMapChunks[i]
                ]
                if let chunkData = try? JSONSerialization.data(withJSONObject: mapObj) {
                    _ = self.sendPhoneMessage(packageName: packageName, jsonData: chunkData)
                }
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private func handleMassDataResponse(subtype: UInt32, fields: [Int: [ProtoFieldValue]]) {
        let status = ProtoReader.firstVarint(fields, 100)
        guard let uploadData = ProtoReader.firstBytes(fields, 24) else {
            onLog?(.ble, "MassData RX subtype=\(subtype) status=\(status.map(String.init) ?? "-")")
            return
        }
        let uploadFields = ProtoReader.parseFields(uploadData)
        guard let ackData = ProtoReader.firstBytes(uploadFields, 2) else { return }
        let ackFields = ProtoReader.parseFields(ackData)
        let errno = ProtoReader.firstVarint(ackFields, 2) ?? 0
        let resumePos = Int(ProtoReader.firstVarint(ackFields, 4) ?? 0)
        let chunkSize = max(128, Int(ProtoReader.firstVarint(ackFields, 5) ?? 512))

        let activeUploadType: UInt32
        switch pendingRpkStage {
        case .waitingUploadAck(let t):
            activeUploadType = t
        case .uploadingChunks:
            onLog?(.ble, "MassData: Bỏ qua DataUploadAck trùng khi đang gửi khối.")
            return
        default:
            activeUploadType = 64
        }

        onLog?(.ble, "DataUploadAck: errno=\(errno) resume=\(resumePos) chunkSize=\(chunkSize) uploadType=\(activeUploadType)")

        if errno != 0 {
            if activeUploadType == 64 {
                onLog?(.warn, "DataUploadAck errno=\(errno) với type=64, thử fallback uploadType=8...")
                sendRpkDataUploadRequest(uploadType: 8)
                return
            }
            pendingRpkStage = .idle
            pendingRpkData = nil
            onRpkInstallProgress?("Band từ chối DataUpload (errno=\(errno)).")
            return
        }

        guard let rpkData = pendingRpkData else { return }
        pendingRpkStage = .uploadingChunks

        // Build Vela-v5 CH_MASS blob: [0x00, uploadType, md5(16B), len(4B LE), rpkData, crc32(4B LE)]
        let md5 = Data(Insecure.MD5.hash(data: rpkData))
        var inner = Data(capacity: 22 + rpkData.count)
        inner.append(0x00)
        inner.append(UInt8(activeUploadType & 0xFF))
        inner.append(md5)
        var sizeLE = UInt32(clamping: rpkData.count).littleEndian
        withUnsafeBytes(of: &sizeLE) { inner.append(contentsOf: $0) }
        inner.append(rpkData)

        var crcLE = MiWearBLEV2.crc32IEEE(inner).littleEndian
        var blob = inner
        withUnsafeBytes(of: &crcLE) { blob.append(contentsOf: $0) }

        // BLE-safe app-layer fragment size (Mi Fitness caps ~880 B; Band BLE V2 slices per ATT MTU)
        let fragSize = min(max(240, chunkSize), 880)
        let totalFragments = (blob.count + fragSize - 1) / fragSize

        onLog?(.ble, "CH_MASS: Đóng gói blob=\(blob.count) B (crc32=\(String(format: "0x%08x", crcLE.littleEndian))) -> \(totalFragments) khối (frag=\(fragSize) B, op=PLAIN)...")
        onRpkInstallProgress?("Đang truyền .rpk (\(totalFragments) khối, \(rpkData.count) B)...")

        rpkFlowTask?.cancel()
        rpkFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for idx in 0..<totalFragments {
                guard !Task.isCancelled else { return }
                let start = idx * fragSize
                let end = min(blob.count, start + fragSize)
                let slice = blob.subdata(in: start..<end)

                var payload = Data(capacity: 6 + slice.count)
                payload.append(MiWearBLEV2.chMass)  // ch = 2 (Mass)
                payload.append(MiWearBLEV2.opPlain) // op = 1 (Plain! Required by Band Vela-v5)
                var totalLE = UInt16(totalFragments).littleEndian
                var index1BasedLE = UInt16(idx + 1).littleEndian
                withUnsafeBytes(of: &totalLE) { payload.append(contentsOf: $0) }
                withUnsafeBytes(of: &index1BasedLE) { payload.append(contentsOf: $0) }
                payload.append(slice)

                let framed = MiWearBLEV2.frame(packetType: MiWearBLEV2.pktData, seq: self.seq, payload: payload)
                self.seq &+= 1
                self.onSendRaw?(framed)

                if idx == 0 || idx + 1 == totalFragments || (idx + 1) % 5 == 0 {
                    self.onRpkInstallProgress?("Đang truyền .rpk: khối \(idx + 1)/\(totalFragments)...")
                }
                try? await Task.sleep(nanoseconds: 65_000_000)
            }

            let pkgName = self.pendingRpkId ?? "RPK"
            self.pendingRpkData = nil
            self.pendingRpkStage = .idle
            self.onLog?(.info, "CH_MASS: Đã truyền đủ \(totalFragments)/\(totalFragments) khối (\(blob.count) B) cho \(pkgName). Chờ Band ghi flash 3s rồi đọc lại danh sách app...")
            self.onRpkInstallProgress?("Đã đẩy xong \(totalFragments) khối (\(rpkData.count) B) — đang xác minh trên Band 10...")

            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, self.state.isAuthenticated else { return }
            self.requestRpkList()
        }
    }

    private func sendAuthNonce() {
        sendCommand(type: MiWearBLEV2.cmdAuthType, subtype: MiWearBLEV2.cmdAuthNonce) { cmd in
            var appVerify = ProtoWriter()
            appVerify.writeBytes(fieldNumber: 1, value: self.phoneNonce)

            var account = ProtoWriter()
            account.writeBytes(fieldNumber: 30, value: appVerify.data)

            cmd.writeBytes(fieldNumber: 3, value: account.data)
        }
    }

    private func handleAuthCommand(subtype: UInt32, fields: [Int: [ProtoFieldValue]]) {
        if subtype == MiWearBLEV2.cmdAuthNonce {
            guard !sentAuthConfirm else { return }
            guard let accountData = ProtoReader.firstBytes(fields, 3) else { return }
            let accountFields = ProtoReader.parseFields(accountData)
            guard let dvData = ProtoReader.firstBytes(accountFields, 31) else { return }
            let dvFields = ProtoReader.parseFields(dvData)
            guard let watchNonce = ProtoReader.firstBytes(dvFields, 1),
                  let watchHmac = ProtoReader.firstBytes(dvFields, 2) else { return }

            let derived = MiWearBLEV2.deriveAuthKeys(secret: secret16, phoneNonce: phoneNonce, watchNonce: watchNonce)
            self.keys = derived

            var verifyMsg = Data()
            verifyMsg.append(watchNonce)
            verifyMsg.append(phoneNonce)
            let expectedHmac = Data(HMAC<SHA256>.authenticationCode(for: verifyMsg, using: SymmetricKey(data: derived.decKey)))

            guard expectedHmac == watchHmac else {
                let err = "Sai AuthKey (vòng từ chối xác thực)."
                state = .failed(err)
                onStateChange?(state)
                onLog?(.error, "BLE V2: \(err)")
                return
            }

            guard !sentAuthConfirm else { return }
            sentAuthConfirm = true
            nonceOK = true
            onLog?(.info, "BLE V2: Vòng tay đã chứng minh đúng AuthKey! Đang gửi AUTH_CONFIRM (AES-CCM)...")

            // CompanionDevice(unknown1=1, phoneApiLevel=17.0, phoneName="iPhone15,2", unknown3=224, region="VN")
            var companion = ProtoWriter()
            companion.writeUInt32(fieldNumber: 1, value: 1)
            companion.writeFloat(fieldNumber: 2, value: 17.0)
            companion.writeString(fieldNumber: 3, value: "iPhone15,2")
            companion.writeUInt32(fieldNumber: 4, value: 224)
            companion.writeString(fieldNumber: 5, value: "VN")

            var ccmNonce = Data(derived.encNonce)
            ccmNonce.append(Data(repeating: 0, count: 8))
            guard let encDeviceInfo = MiWearBLEV2.aes128CCM(key: derived.encKey, nonce12: ccmNonce, plaintext: companion.data, macLength: 4) else {
                state = .failed("Lỗi mã hóa AES-CCM")
                onStateChange?(state)
                return
            }

            var confirmMsg = Data()
            confirmMsg.append(phoneNonce)
            confirmMsg.append(watchNonce)
            let encNoncesHmac = Data(HMAC<SHA256>.authenticationCode(for: confirmMsg, using: SymmetricKey(data: derived.encKey)))

            sendCommand(type: MiWearBLEV2.cmdAuthType, subtype: MiWearBLEV2.cmdAuthConfirm) { cmd in
                var appConfirm = ProtoWriter()
                appConfirm.writeBytes(fieldNumber: 1, value: encNoncesHmac)
                appConfirm.writeBytes(fieldNumber: 2, value: encDeviceInfo)

                var account = ProtoWriter()
                account.writeBytes(fieldNumber: 32, value: appConfirm.data)

                cmd.writeBytes(fieldNumber: 3, value: account.data)
            }
        } else if subtype == MiWearBLEV2.cmdAuthConfirm {
            guard nonceOK else { return }
            state = .authenticated(model: nil, firmware: nil)
            onStateChange?(state)
            onLog?(.info, "BLE V2: Xác thực Mi Band 10 THÀNH CÔNG! Đang đọc DeviceInfo & RpkList...")
            sendCommand(type: MiWearBLEV2.cmdSystemType, subtype: MiWearBLEV2.cmdSystemDeviceInfo)
            startKeepalive()
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard let self, self.state.isAuthenticated else { return }
                self.requestRpkList()
            }
        }
    }

    private func handleDeviceInfoResponse(fields: [Int: [ProtoFieldValue]]) {
        guard let sysData = ProtoReader.firstBytes(fields, 4) else { return }
        let sysFields = ProtoReader.parseFields(sysData)
        guard let devInfoData = ProtoReader.firstBytes(sysFields, 3) else { return }
        let devFields = ProtoReader.parseFields(devInfoData)
        let firmware = ProtoReader.firstString(devFields, 1)
        let model = ProtoReader.firstString(devFields, 2)
        state = .authenticated(model: model, firmware: firmware)
        onStateChange?(state)
        onLog?(.info, "Mi Band 10 đã sẵn sàng: model=\(model ?? "?") • firmware=\(firmware ?? "?")")
    }

    private static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }
}
