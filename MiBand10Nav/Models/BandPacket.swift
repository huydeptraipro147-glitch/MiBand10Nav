import Foundation

/// High-level navigation payload mirrored to the Xiaomi Mi Band 10 companion screen.
struct BandNavigationPacket: Equatable {
    let sequenceNumber: UInt16
    let direction: TurnDirection
    let distanceMeters: Int
    let streetName: String
    let instruction: String
    let heading: Double // Degrees 0...359.9
    let speedKmh: Double
    let isNavigating: Bool
    let timestamp: Date
    let miniMapBytes: Data

    static let sampleIdle = BandNavigationPacket(
        sequenceNumber: 1,
        direction: .straight,
        distanceMeters: 890,
        streetName: "Đường Nguyễn Huệ",
        instruction: "Đi thẳng trên Đường Nguyễn Huệ",
        heading: 24,
        speedKmh: 0,
        isNavigating: false,
        timestamp: Date(),
        miniMapBytes: Data()
    )

    /// Binary frame format (little-endian):
    /// [0..1]   Magic bytes: 0x4D 0x42 ("MB")
    /// [2]      Protocol version: 0x01
    /// [3..4]   Sequence number (UInt16)
    /// [5]      Direction enum rawValue (UInt8)
    /// [6..9]   Distance in meters (UInt32)
    /// [10..11] Heading in degrees 0..359 (UInt16)
    /// [12]     Flags: bit0 = isNavigating, bit1 = hasMiniMap
    /// [13]     Street name UTF-8 byte length (max 120)
    /// [14..N]  Street name UTF-8 bytes
    /// [..+2]   Mini-map payload byte length (UInt16)
    /// [..+M]   Mini-map compressed bytes (JPEG target 4-8 KB)
    /// [end-2]  CRC-16/CCITT checksum (UInt16)
    func encodeBinaryFrame() -> Data {
        var data = Data()
        data.reserveCapacity(16 + min(streetName.utf8.count, 120) + miniMapBytes.count + 4)

        // Header
        data.append(contentsOf: [0x4D, 0x42, 0x01])
        data.appendLittleEndian(sequenceNumber)
        data.append(direction.rawValue)

        let safeDistance = UInt32(clamping: max(0, distanceMeters))
        data.appendLittleEndian(safeDistance)

        let normalizedHeading = heading.truncatingRemainder(dividingBy: 360)
        let headingInt = UInt16(max(0, min(359, Int((normalizedHeading < 0 ? normalizedHeading + 360 : normalizedHeading).rounded()))))
        data.appendLittleEndian(headingInt)

        var flags: UInt8 = 0
        if isNavigating { flags |= 0x01 }
        if !miniMapBytes.isEmpty { flags |= 0x02 }
        data.append(flags)

        // Street name (safely truncated on UTF-8 boundary)
        let truncatedStreet = Self.truncateUTF8(streetName, maxBytes: 120)
        data.append(UInt8(truncatedStreet.count))
        data.append(truncatedStreet)

        // Mini-map payload
        let maxMapLen = min(miniMapBytes.count, Int(UInt16.max))
        data.appendLittleEndian(UInt16(maxMapLen))
        if maxMapLen > 0 {
            data.append(miniMapBytes.prefix(maxMapLen))
        }

        // Trailing CRC-16/CCITT
        let crc = Self.crc16CCITT(data)
        data.appendLittleEndian(crc)

        return data
    }

    /// Splits a framed binary payload into MTU-safe BLE chunks.
    /// Each chunk header is 2 bytes: [chunkIndex (0-based), totalChunks].
    static func chunkFrame(_ frame: Data, mtu: Int = 182) -> [Data] {
        let usablePayload = max(20, mtu - 2)
        let totalChunks = max(1, Int(ceil(Double(frame.count) / Double(usablePayload))))
        let clampedTotal = min(totalChunks, 255)

        var chunks: [Data] = []
        chunks.reserveCapacity(clampedTotal)

        for idx in 0..<clampedTotal {
            let start = idx * usablePayload
            guard start < frame.count else { break }
            let end = min(frame.count, start + usablePayload)

            var chunk = Data()
            chunk.reserveCapacity(2 + (end - start))
            chunk.append(UInt8(idx))
            chunk.append(UInt8(clampedTotal))
            chunk.append(frame.subdata(in: start..<end))
            chunks.append(chunk)
        }

        return chunks
    }

    static func crc16CCITT(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                if (crc & 0x8000) != 0 {
                    crc = (crc << 1) ^ 0x1021
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> Data {
        var result = Data()
        for character in text {
            let encoded = Data(String(character).utf8)
            if result.count + encoded.count > maxBytes {
                break
            }
            result.append(encoded)
        }
        return result
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { buffer in
            append(contentsOf: buffer)
        }
    }
}
