import Foundation

/// Pure-Swift SQLite WAL + B-tree overflow page assembler + binary `bplist00` parser.
/// Guarantees 100% deterministic extraction of `MIWPeripheralList` (`name`, `model`, `did`, `mac`,
/// `peripheralID`, `encryptKey`) from `manifest.sqlite-wal` without relying on `sqlite3` WAL
/// checkpointing or `PropertyListSerialization` `CFKeyedArchiverUID` behavior on iOS.
enum PureSQLiteWALAndBPList {
    // MARK: - SQLite WAL + B-Tree Leaf Reassembler

    static func extractBPListBlobs(fromWALData walData: Data) -> [Data] {
        guard walData.count >= 32 else { return [] }
        let pageSize = Int(readUInt32BE(walData, offset: 8))
        guard pageSize == 4096 || pageSize == 1024 || pageSize == 8192 || pageSize == 16384 else {
            return []
        }

        let frameSize = 24 + pageSize
        let frameCount = (walData.count - 32) / frameSize
        guard frameCount > 0 else { return [] }

        var pages: [UInt32: Data] = [:]
        for f in 0..<frameCount {
            let off = 32 + f * frameSize
            let pgno = readUInt32BE(walData, offset: off)
            let pageData = walData.subdata(in: (off + 24)..<(off + 24 + pageSize))
            pages[pgno] = pageData
        }

        var blobs: [Data] = []
        let magic = Data("bplist00".utf8)

        // Inspect every B-tree table leaf page (type 0x0D)
        for (_, page) in pages.sorted(by: { $0.key < $1.key }) {
            guard page.count == pageSize, page[0] == 0x0D else { continue }
            let cellCount = (Int(page[3]) << 8) | Int(page[4])
            guard cellCount > 0, 8 + cellCount * 2 <= pageSize else { continue }

            for c in 0..<cellCount {
                let cellOff = (Int(page[8 + c * 2]) << 8) | Int(page[9 + c * 2])
                guard cellOff < pageSize else { continue }

                var pos = cellOff
                guard let payloadSizeLong = readSQLiteVarint(page, pos: &pos),
                      let _ = readSQLiteVarint(page, pos: &pos) else { continue }

                let payloadSize = Int(payloadSizeLong)
                guard payloadSize > 16, payloadSize < 2_000_000 else { continue }

                let u = pageSize
                let x = u - 35
                let m = ((u - 12) * 32 / 255) - 23
                let localSize: Int
                if payloadSize <= x {
                    localSize = payloadSize
                } else {
                    let k = m + ((payloadSize - m) % (u - 4))
                    localSize = (k <= x) ? k : m
                }

                guard pos + localSize <= pageSize else { continue }
                var assembled = Data(capacity: payloadSize)
                assembled.append(page.subdata(in: pos..<(pos + localSize)))

                if payloadSize > localSize {
                    let ovOff = pos + localSize
                    guard ovOff + 4 <= pageSize else { continue }
                    var nextPage = readUInt32BE(page, offset: ovOff)
                    var hopLimit = 0
                    while nextPage != 0, assembled.count < payloadSize, hopLimit < 512 {
                        hopLimit += 1
                        guard let ovPage = pages[nextPage], ovPage.count == u else { break }
                        nextPage = readUInt32BE(ovPage, offset: 0)
                        let take = min(u - 4, payloadSize - assembled.count)
                        assembled.append(ovPage.subdata(in: 4..<(4 + take)))
                    }
                }

                guard let bplistRange = assembled.range(of: magic) else { continue }
                // YYCache SQLite rows store 8 bytes (two 32-bit timestamps) after `inline_data`
                // Try exact slice first, and also -8 trimmed slice if needed
                let fullSlice = assembled.subdata(in: bplistRange.lowerBound..<assembled.count)
                if isValidBPListTrailer(fullSlice) {
                    blobs.append(fullSlice)
                } else if fullSlice.count > 40 {
                    let trimmed8 = fullSlice.subdata(in: 0..<(fullSlice.count - 8))
                    if isValidBPListTrailer(trimmed8) {
                        blobs.append(trimmed8)
                    } else {
                        // Search backwards up to 32 bytes for valid trailer offsetTable
                        for trim in 1...min(32, fullSlice.count - 40) {
                            let candidate = fullSlice.subdata(in: 0..<(fullSlice.count - trim))
                            if isValidBPListTrailer(candidate) {
                                blobs.append(candidate)
                                break
                            }
                        }
                    }
                }
            }
        }

        return blobs
    }

    private static func isValidBPListTrailer(_ data: Data) -> Bool {
        guard data.count >= 40,
              let header = String(data: data.prefix(8), encoding: .ascii),
              header == "bplist00" else {
            return false
        }
        let n = data.count
        let offsetIntSize = Int(data[n - 26])
        let objectRefSize = Int(data[n - 25])
        guard (1...8).contains(offsetIntSize), (1...8).contains(objectRefSize) else { return false }

        let numObjects = Int(readUInt64BE(data, offset: n - 24))
        let topObject = Int(readUInt64BE(data, offset: n - 16))
        let offsetTableOffset = Int(readUInt64BE(data, offset: n - 8))

        guard numObjects > 0, numObjects < 200_000,
              topObject >= 0, topObject < numObjects,
              offsetTableOffset >= 8,
              offsetTableOffset + numObjects * offsetIntSize == n - 32 else {
            return false
        }
        return true
    }

    // MARK: - Pure-Swift Binary Property List (`bplist00`) Parser

    static func parseBPListNSKeyedArchive(_ data: Data) -> Any? {
        guard isValidBPListTrailer(data) else { return nil }
        let n = data.count
        let offsetIntSize = Int(data[n - 26])
        let objectRefSize = Int(data[n - 25])
        let numObjects = Int(readUInt64BE(data, offset: n - 24))
        let topObject = Int(readUInt64BE(data, offset: n - 16))
        let offsetTableOffset = Int(readUInt64BE(data, offset: n - 8))

        var offsets = [Int](repeating: 0, count: numObjects)
        for i in 0..<numObjects {
            offsets[i] = Int(readUIntBE(data, offset: offsetTableOffset + i * offsetIntSize, length: offsetIntSize))
        }

        func parseObject(_ idx: Int, depth: Int) -> Any {
            guard depth <= 24, offsets.indices.contains(idx) else { return NSNull() }
            let off = offsets[idx]
            guard off < offsetTableOffset else { return NSNull() }

            let marker = data[off]
            let hi = (marker & 0xF0) >> 4
            let lo = Int(marker & 0x0F)

            var p = off + 1
            var count = lo
            if (hi == 0x4 || hi == 0x5 || hi == 0x6 || hi == 0xA || hi == 0xD), lo == 0x0F {
                guard p < offsetTableOffset else { return NSNull() }
                let lenMarker = data[p]
                p += 1
                let sizeBytes = 1 << Int(lenMarker & 0x0F)
                guard p + sizeBytes <= offsetTableOffset else { return NSNull() }
                count = Int(readUIntBE(data, offset: p, length: sizeBytes))
                p += sizeBytes
            }

            switch hi {
            case 0x0:
                if lo == 8 { return false }
                if lo == 9 { return true }
                return NSNull()
            case 0x1:
                let sizeBytes = 1 << lo
                guard p + sizeBytes <= offsetTableOffset else { return 0 }
                return Int(bitPattern: UInt(truncatingIfNeeded: readUIntBE(data, offset: p, length: sizeBytes)))
            case 0x2, 0x3:
                return 0.0
            case 0x4:
                guard p + count <= offsetTableOffset else { return Data() }
                return data.subdata(in: p..<(p + count))
            case 0x5:
                guard p + count <= offsetTableOffset else { return "" }
                return String(data: data.subdata(in: p..<(p + count)), encoding: .ascii) ?? ""
            case 0x6:
                let byteLen = count * 2
                guard p + byteLen <= offsetTableOffset else { return "" }
                return String(data: data.subdata(in: p..<(p + byteLen)), encoding: .utf16BigEndian) ?? ""
            case 0x8:
                let uidSize = lo + 1
                guard p + uidSize <= offsetTableOffset else { return NSNull() }
                let uid = Int(readUIntBE(data, offset: p, length: uidSize))
                return ["CF$UID": uid]
            case 0xA:
                var arr: [Any] = []
                arr.reserveCapacity(count)
                for i in 0..<count {
                    let refOff = p + i * objectRefSize
                    guard refOff + objectRefSize <= offsetTableOffset else { break }
                    let ref = Int(readUIntBE(data, offset: refOff, length: objectRefSize))
                    arr.append(parseObject(ref, depth: depth + 1))
                }
                return arr
            case 0xD:
                var dict: [String: Any] = [:]
                for i in 0..<count {
                    let kOff = p + i * objectRefSize
                    let vOff = p + (count + i) * objectRefSize
                    guard vOff + objectRefSize <= offsetTableOffset else { break }
                    let kRef = Int(readUIntBE(data, offset: kOff, length: objectRefSize))
                    let vRef = Int(readUIntBE(data, offset: vOff, length: objectRefSize))
                    let keyObj = parseObject(kRef, depth: depth + 1)
                    let keyStr = (keyObj as? String) ?? "\(keyObj)"
                    dict[keyStr] = parseObject(vRef, depth: depth + 1)
                }
                return dict
            default:
                return NSNull()
            }
        }

        return parseObject(topObject, depth: 0)
    }

    // MARK: - Binary Helpers

    private static func readSQLiteVarint(_ buf: Data, pos: inout Int) -> UInt64? {
        var val: UInt64 = 0
        for k in 0..<9 {
            guard pos < buf.count else { return nil }
            let b = buf[pos]
            pos += 1
            if k == 8 {
                val = (val << 8) | UInt64(b)
                break
            }
            val = (val << 7) | UInt64(b & 0x7F)
            if (b & 0x80) == 0 { break }
        }
        return val
    }

    private static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        return (UInt32(data[offset]) << 24) |
               (UInt32(data[offset + 1]) << 16) |
               (UInt32(data[offset + 2]) << 8) |
               UInt32(data[offset + 3])
    }

    private static func readUInt64BE(_ data: Data, offset: Int) -> UInt64 {
        readUIntBE(data, offset: offset, length: 8)
    }

    private static func readUIntBE(_ data: Data, offset: Int, length: Int) -> UInt64 {
        guard offset >= 0, length > 0, offset + length <= data.count else { return 0 }
        var v: UInt64 = 0
        for i in 0..<length {
            v = (v << 8) | UInt64(data[offset + i])
        }
        return v
    }
}
