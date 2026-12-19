import Foundation
import SQLite3

struct MiFitnessDevice: Identifiable, Equatable, Hashable, Codable {
    let id: String
    let name: String
    let model: String
    let did: String
    let mac: String
    let peripheralID: UUID?
    let encryptKey: String?
    let region: String
    let isCurrent: Bool

    var maskedAuthKey: String {
        guard let key = encryptKey, key.count >= 8 else {
            return encryptKey == nil ? "Không có" : "••••"
        }
        return "\(key.prefix(4))••••\(key.suffix(4))"
    }
}

struct MiFitnessDeviceProfile: Codable, Equatable {
    var name: String
    var macAddress: String
    var authKeyHex: String
    var peripheralIDString: String?
    var sourceFileName: String
    var importedAt: Date

    var peripheralUUID: UUID? {
        guard let peripheralIDString else { return nil }
        return UUID(uuidString: peripheralIDString)
    }

    var maskedAuthKey: String {
        let clean = authKeyHex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 8 else { return clean.isEmpty ? "Chưa có" : "••••" }
        return "\(clean.prefix(4))••••\(clean.suffix(4))"
    }
}

struct MiFitnessImportReport {
    let devices: [MiFitnessDevice]
    let profile: MiFitnessDeviceProfile?
    let filesScanned: Int
    let sampleFiles: [String]
}

/// Pure-Swift importer for iOS `Mi Fitness / MHWCahe` (`YYCache` SQLite + WAL + `bplist00` `NSKeyedArchiver`),
/// with fallback support for `MIWDataLog/DataBaserecord.db-wal` and plain JSON/TXT exports.
enum MiFitnessProfileImporter {
    private static let supportedFallbackExtensions: Set<String> = [
        "json", "txt", "log", "cfg", "ini", "plist", "xml",
        "db", "db-wal", "sqlite", "sqlite3", "sqlite-wal", "wal", "dat", "bin", "bak", ""
    ]

    static func importWithReport(from url: URL) -> MiFitnessImportReport {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return MiFitnessImportReport(devices: [], profile: nil, filesScanned: 0, sampleFiles: [])
        }

        // 1. Primary path: MHWCahe YYCache (`VirtualDevice_registerList` & `VirtualDevice_currentConnectDeviceDid`)
        var mhwTrace = ""
        if isDir.boolValue {
            let result = importMHWCaheDevices(from: url)
            mhwTrace = result.trace
            if !result.devices.isEmpty {
                let primary = result.devices[0]
                let profile = MiFitnessDeviceProfile(
                    name: primary.model.isEmpty ? primary.name : "\(primary.name) (\(primary.model))",
                    macAddress: primary.mac,
                    authKeyHex: primary.encryptKey ?? "",
                    peripheralIDString: primary.peripheralID?.uuidString,
                    sourceFileName: "MHWCahe (\(primary.region.isEmpty ? "yycache" : primary.region))",
                    importedAt: Date()
                )
                return MiFitnessImportReport(
                    devices: result.devices,
                    profile: profile,
                    filesScanned: result.devices.count,
                    sampleFiles: ["VirtualDevice_registerList", mhwTrace]
                )
            }
        }

        // 2. Fallback path: scan MIWDataLog / JSON / TXT / WAL files
        let fb = fallbackScan(from: url, isDirectory: isDir.boolValue)
        if !mhwTrace.isEmpty {
            return MiFitnessImportReport(
                devices: fb.devices,
                profile: fb.profile,
                filesScanned: fb.filesScanned,
                sampleFiles: ["MHWCahe[\(mhwTrace)]"] + fb.sampleFiles
            )
        }
        return fb
    }

    static func importFromURL(_ url: URL) -> MiFitnessDeviceProfile? {
        importWithReport(from: url).profile
    }

    // MARK: - MHWCahe YYCache Reader

    private static func importMHWCaheDevices(from rootURL: URL) -> (devices: [MiFitnessDevice], trace: String) {
        var registerDirs: [URL] = []
        var currentDidDirs: [URL] = []

        if rootURL.lastPathComponent == "VirtualDevice_registerList" {
            registerDirs.append(rootURL)
        } else if rootURL.lastPathComponent == "VirtualDevice_currentConnectDeviceDid" {
            currentDidDirs.append(rootURL)
        }

        if let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let itemURL as URL in enumerator {
                let values = try? itemURL.resourceValues(forKeys: [.isDirectoryKey])
                guard values?.isDirectory == true else { continue }
                let folderName = itemURL.lastPathComponent
                if folderName == "VirtualDevice_registerList" {
                    registerDirs.append(itemURL)
                } else if folderName == "VirtualDevice_currentConnectDeviceDid" {
                    currentDidDirs.append(itemURL)
                }
            }
        }

        // Collect currently connected DIDs
        var currentDids = Set<String>()
        for dir in currentDidDirs {
            let rows = readYYCacheRows(in: dir, keyPrefix: "currentConnectDeviceDid_%")
            for row in rows {
                if let resolved = decodeBPListNSKeyedArchive(row.blob),
                   let did = extractCurrentDid(from: resolved) {
                    currentDids.insert(did)
                }
            }
        }

        // Collect registered devices
        var devicesByKey: [String: MiFitnessDevice] = [:]
        var debugSteps: [String] = ["dirs=\(registerDirs.count)"]
        for dir in registerDirs {
            var rows = readYYCacheRows(in: dir, keyPrefix: "registerList_%")
            // Pure-Swift SQLite WAL + overflow page fallback if sqlite3 returned 0 rows
            if rows.isEmpty {
                let walURL = dir.appendingPathComponent("manifest.sqlite-wal")
                if let walData = try? Data(contentsOf: walURL) {
                    let blobs = PureSQLiteWALAndBPList.extractBPListBlobs(fromWALData: walData)
                    rows = blobs.map { YYCacheRow(key: "registerList_wal", blob: $0) }
                    debugSteps.append("pureWAL=\(rows.count)")
                }
            }
            debugSteps.append("rows=\(rows.count)")
            for row in rows {
                let region = row.key.replacingOccurrences(of: "registerList_", with: "")
                if let resolved = decodeBPListNSKeyedArchive(row.blob) {
                    var parsed = extractDevices(from: resolved, region: region, currentDids: currentDids)
                    if parsed.isEmpty {
                        parsed = extractDevicesFromObjectsPool(row.blob, region: region, currentDids: currentDids)
                    }
                    debugSteps.append("parsed(\(region))=\(parsed.count)")
                    for device in parsed {
                        let dedupKey = device.did.isEmpty ? device.id : device.did
                        if let existing = devicesByKey[dedupKey] {
                            if (existing.encryptKey == nil && device.encryptKey != nil) || (!existing.isCurrent && device.isCurrent) {
                                devicesByKey[dedupKey] = device
                            }
                        } else {
                            devicesByKey[dedupKey] = device
                        }
                    }
                } else {
                    debugSteps.append("bplist=nil(\(row.blob.count)B)")
                }
            }
        }

        let sorted = devicesByKey.values.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            let lhsHasKey = lhs.encryptKey != nil
            let rhsHasKey = rhs.encryptKey != nil
            if lhsHasKey != rhsHasKey { return lhsHasKey }
            return lhs.name < rhs.name
        }
        return (sorted, debugSteps.joined(separator: ","))
    }

    private struct YYCacheRow {
        let key: String
        let blob: Data
    }

    /// Copies `manifest.sqlite`, `manifest.sqlite-wal`, and `manifest.sqlite-shm` into a unique temp folder
    /// so SQLite cleanly merges the `-wal` file even when the source in Files is read-only.
    private static func readYYCacheRows(in directoryURL: URL, keyPrefix: String) -> [YYCacheRow] {
        let sqliteURL = directoryURL.appendingPathComponent("manifest.sqlite")
        guard FileManager.default.fileExists(atPath: sqliteURL.path) else { return [] }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("miband_yycache_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return []
        }
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        for fileName in ["manifest.sqlite", "manifest.sqlite-wal", "manifest.sqlite-shm"] {
            let src = directoryURL.appendingPathComponent(fileName)
            let dst = tempDir.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: src.path) {
                try? FileManager.default.copyItem(at: src, to: dst)
            }
        }

        let tempDBPath = tempDir.appendingPathComponent("manifest.sqlite").path
        var db: OpaquePointer?
        if sqlite3_open_v2(tempDBPath, &db, SQLITE_OPEN_READWRITE, nil) != SQLITE_OK {
            if let db { sqlite3_close(db) }
            db = nil
            guard sqlite3_open_v2(tempDBPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
                if let db { sqlite3_close(db) }
                return []
            }
        }
        defer {
            if let db { sqlite3_close(db) }
        }

        let sql = "SELECT key, inline_data, filename FROM manifest WHERE key LIKE ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return readWithoutFilenameColumn(db: db, keyPrefix: keyPrefix)
        }
        defer { sqlite3_finalize(stmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, keyPrefix, -1, SQLITE_TRANSIENT)

        var results: [YYCacheRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let keyCStr = sqlite3_column_text(stmt, 0) else { continue }
            let key = String(cString: keyCStr)

            var blobData: Data?
            if let bytes = sqlite3_column_blob(stmt, 1) {
                let len = Int(sqlite3_column_bytes(stmt, 1))
                if len > 0 {
                    blobData = Data(bytes: bytes, count: len)
                }
            }

            // Fallback to external `data/<filename>` if inline_data is empty
            if blobData == nil, let fnameCStr = sqlite3_column_text(stmt, 2) {
                let externalName = String(cString: fnameCStr)
                let extURL = directoryURL.appendingPathComponent("data").appendingPathComponent(externalName)
                if let extData = try? Data(contentsOf: extURL), !extData.isEmpty {
                    blobData = extData
                }
            }

            if let blobData {
                results.append(YYCacheRow(key: key, blob: blobData))
            }
        }

        return results
    }

    private static func readWithoutFilenameColumn(db: OpaquePointer?, keyPrefix: String) -> [YYCacheRow] {
        guard let db else { return [] }
        let sql = "SELECT key, inline_data FROM manifest WHERE key LIKE ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, keyPrefix, -1, SQLITE_TRANSIENT)

        var results: [YYCacheRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let keyCStr = sqlite3_column_text(stmt, 0),
                  let bytes = sqlite3_column_blob(stmt, 1) else { continue }
            let key = String(cString: keyCStr)
            let len = Int(sqlite3_column_bytes(stmt, 1))
            if len > 0 {
                results.append(YYCacheRow(key: key, blob: Data(bytes: bytes, count: len)))
            }
        }
        return results
    }

    // MARK: - bplist00 (NSKeyedArchiver) Manual Resolver

    static func decodeBPListNSKeyedArchive(_ data: Data) -> Any? {
        guard data.count >= 8,
              let header = String(data: data.prefix(8), encoding: .ascii),
              header.hasPrefix("bplist") else {
            return nil
        }

        // Try Pure-Swift bplist00 parser first (guarantees clean `["CF$UID": Int]` dictionaries)
        if let pureRoot = PureSQLiteWALAndBPList.parseBPListNSKeyedArchive(data) as? [String: Any],
           let objects = pureRoot["$objects"] as? [Any],
           let top = pureRoot["$top"] as? [String: Any],
           let rootEntry = top["root"] ?? top.values.first {
            return resolveUID(rootEntry, objects: objects, depth: 0)
        }

        guard let rawBinary = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return nil
        }

        // Convert to XML plist and re-parse so opaque `CFKeyedArchiverUID` objects
        // become standard `["CF$UID": Int]` dictionaries reliably across all iOS versions.
        let normalizedRaw: Any
        if let xmlData = try? PropertyListSerialization.data(fromPropertyList: rawBinary, format: .xml, options: 0),
           let xmlParsed = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) {
            normalizedRaw = xmlParsed
        } else {
            normalizedRaw = rawBinary
        }

        guard let rootDict = normalizedRaw as? [String: Any],
              let objects = rootDict["$objects"] as? [Any],
              let top = rootDict["$top"] as? [String: Any] else {
            return normalizedRaw
        }

        let rootEntry = top["root"] ?? top.values.first
        guard let rootEntry else { return nil }
        return resolveUID(rootEntry, objects: objects, depth: 0)
    }

    private static func extractUIDIndex(_ value: Any) -> Int? {
        // 1. Dictionary form `["CF$UID": 1]`
        if let dict = value as? [String: Any], dict.count == 1, let uidVal = dict["CF$UID"] {
            if let intVal = uidVal as? Int { return intVal }
            if let numVal = uidVal as? NSNumber { return numVal.intValue }
        }
        // 2. CoreFoundation opaque `CFKeyedArchiverUID` returned by PropertyListSerialization on iOS
        let desc = String(describing: value)
        if desc.contains("CFKeyedArchiverUID"),
           let match = firstMatch(in: desc, pattern: #"value\s*=\s*(\d+)"#, captureGroup: 1),
           let idx = Int(match) {
            return idx
        }
        return nil
    }

    private static func resolveUID(_ value: Any, objects: [Any], depth: Int) -> Any {
        guard depth <= 16 else { return value }

        if let index = extractUIDIndex(value), objects.indices.contains(index) {
            return resolveUID(objects[index], objects: objects, depth: depth + 1)
        }

        if let str = value as? String, str == "$null" {
            return NSNull()
        }

        if let array = value as? [Any] {
            return array.map { resolveUID($0, objects: objects, depth: depth + 1) }
        }

        if let dict = value as? [String: Any] {
            // NSArray wrapper
            if let nsObjects = dict["NS.objects"] as? [Any], dict["NS.keys"] == nil {
                return nsObjects.map { resolveUID($0, objects: objects, depth: depth + 1) }
            }

            // NSDictionary wrapper
            if let nsKeys = dict["NS.keys"] as? [Any], let nsValues = dict["NS.objects"] as? [Any] {
                var mapped: [String: Any] = [:]
                for (k, v) in zip(nsKeys, nsValues) {
                    let resolvedKey = resolveUID(k, objects: objects, depth: depth + 1)
                    let keyString = (resolvedKey as? String) ?? "\(resolvedKey)"
                    mapped[keyString] = resolveUID(v, objects: objects, depth: depth + 1)
                }
                return mapped
            }

            // Standard object dictionary (MIWPeripheral / MIWPeripheralList)
            var resolvedDict: [String: Any] = [:]
            for (k, v) in dict {
                resolvedDict[k] = resolveUID(v, objects: objects, depth: depth + 1)
            }
            return resolvedDict
        }

        return value
    }

    private static func extractCurrentDid(from resolved: Any) -> String? {
        if let str = resolved as? String, str != "$null", !str.isEmpty {
            return str
        }
        if let dict = resolved as? [String: Any] {
            if let did = stringValue(dict["did"]) ?? stringValue(dict["sid"]) {
                return did
            }
        }
        return nil
    }

    private static func extractDevicesFromObjectsPool(_ blob: Data, region: String, currentDids: Set<String>) -> [MiFitnessDevice] {
        guard let rawBinary = try? PropertyListSerialization.propertyList(from: blob, options: [], format: nil) else {
            return []
        }
        let normalizedRaw: Any
        if let xmlData = try? PropertyListSerialization.data(fromPropertyList: rawBinary, format: .xml, options: 0),
           let xmlParsed = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) {
            normalizedRaw = xmlParsed
        } else {
            normalizedRaw = rawBinary
        }
        guard let rootDict = normalizedRaw as? [String: Any],
              let objects = rootDict["$objects"] as? [Any] else {
            return []
        }

        var candidateDicts: [[String: Any]] = []
        for obj in objects {
            guard let dict = obj as? [String: Any] else { continue }
            if dict["encryptKey"] != nil || dict["mac"] != nil || dict["peripheralID"] != nil || dict["model"] != nil {
                if let resolved = resolveUID(dict, objects: objects, depth: 0) as? [String: Any] {
                    candidateDicts.append(resolved)
                }
            }
        }
        return extractDevices(from: candidateDicts, region: region, currentDids: currentDids)
    }

    private static func extractDevices(from resolved: Any, region: String, currentDids: Set<String>) -> [MiFitnessDevice] {
        var rawItems: [[String: Any]] = []

        if let list = resolved as? [[String: Any]] {
            rawItems = list
        } else if let dict = resolved as? [String: Any] {
            if let list = dict["list"] as? [[String: Any]] {
                rawItems = list
            } else if let listAny = dict["list"] as? [Any] {
                rawItems = listAny.compactMap { $0 as? [String: Any] }
            } else if dict["model"] != nil || dict["mac"] != nil || dict["encryptKey"] != nil {
                rawItems = [dict]
            }
        }

        return rawItems.compactMap { item in
            let rawName = stringValue(item["name"]) ?? stringValue(item["deviceName"]) ?? "Mi Band 10"
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = stringValue(item["model"]) ?? ""
            let did = stringValue(item["did"]) ?? stringValue(item["sid"]) ?? ""
            let mac = (stringValue(item["mac"]) ?? stringValue(item["macAddress"]) ?? "").uppercased()
            let periphStr = stringValue(item["peripheralID"]) ?? stringValue(item["peripheralId"])
            let peripheralID = periphStr.flatMap { UUID(uuidString: $0) }

            let rawKey = stringValue(item["encryptKey"]) ?? stringValue(item["authKey"])
            let validKey = validateHex32(rawKey)

            guard !name.isEmpty || !model.isEmpty || !mac.isEmpty || validKey != nil else {
                return nil
            }

            let deviceId = !did.isEmpty ? did : (!mac.isEmpty ? mac : (peripheralID?.uuidString ?? UUID().uuidString))
            return MiFitnessDevice(
                id: deviceId,
                name: name.isEmpty ? "Mi Band 10" : name,
                model: model,
                did: did,
                mac: mac,
                peripheralID: peripheralID,
                encryptKey: validKey,
                region: region,
                isCurrent: !did.isEmpty && currentDids.contains(did)
            )
        }
    }

    private static func stringValue(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "$null" { return nil }
            return trimmed
        }
        if let num = raw as? NSNumber {
            return num.stringValue
        }
        return nil
    }

    private static func validateHex32(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard clean.count == 32 else { return nil }
        let valid = clean.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
        return valid ? clean : nil
    }

    // MARK: - Legacy / Plaintext Fallback Scanner

    private static func fallbackScan(from url: URL, isDirectory: Bool) -> MiFitnessImportReport {
        var candidateFiles: [URL] = []
        if isDirectory {
            if let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let fileURL as URL in enumerator {
                    let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                    guard values?.isRegularFile == true else { continue }
                    if supportedFallbackExtensions.contains(fileURL.pathExtension.lowercased()) {
                        candidateFiles.append(fileURL)
                    }
                    if candidateFiles.count >= 250 { break }
                }
            }
        } else {
            candidateFiles = [url]
        }

        candidateFiles.sort { priorityScore(for: $0) > priorityScore(for: $1) }
        var scanned = 0
        let sampleFiles = candidateFiles.prefix(5).map { $0.lastPathComponent }

        for fileURL in candidateFiles {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                  let size = attrs[.size] as? NSNumber,
                  size.intValue > 0 && size.intValue <= 20_000_000,
                  let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe)
            else { continue }

            scanned += 1
            // Scan embedded bplist00 payloads inside standalone .wal / .sqlite / data files
            let embedded = extractEmbeddedBPListDevices(from: data)
            if !embedded.isEmpty {
                let primary = embedded[0]
                let profile = MiFitnessDeviceProfile(
                    name: primary.model.isEmpty ? primary.name : "\(primary.name) (\(primary.model))",
                    macAddress: primary.mac,
                    authKeyHex: primary.encryptKey ?? "",
                    peripheralIDString: primary.peripheralID?.uuidString,
                    sourceFileName: fileURL.lastPathComponent,
                    importedAt: Date()
                )
                return MiFitnessImportReport(devices: embedded, profile: profile, filesScanned: scanned, sampleFiles: sampleFiles)
            }

            let text = extractSearchableText(from: data)
            if let profile = parseText(text, sourceFileName: fileURL.lastPathComponent) {
                let device = MiFitnessDevice(
                    id: profile.macAddress.isEmpty ? profile.name : profile.macAddress,
                    name: profile.name,
                    model: "",
                    did: "",
                    mac: profile.macAddress,
                    peripheralID: nil,
                    encryptKey: validateHex32(profile.authKeyHex),
                    region: "",
                    isCurrent: false
                )
                return MiFitnessImportReport(devices: [device], profile: profile, filesScanned: scanned, sampleFiles: sampleFiles)
            }
        }

        return MiFitnessImportReport(devices: [], profile: nil, filesScanned: scanned, sampleFiles: sampleFiles)
    }

    private static func extractEmbeddedBPListDevices(from data: Data) -> [MiFitnessDevice] {
        // 1. If the file is a SQLite WAL (`manifest.sqlite-wal`), reassemble overflow pages first!
        let walBlobs = PureSQLiteWALAndBPList.extractBPListBlobs(fromWALData: data)
        if !walBlobs.isEmpty {
            var walDevices: [MiFitnessDevice] = []
            for blob in walBlobs {
                if let resolved = decodeBPListNSKeyedArchive(blob) {
                    var parsed = extractDevices(from: resolved, region: "wal", currentDids: [])
                    if parsed.isEmpty {
                        parsed = extractDevicesFromObjectsPool(blob, region: "wal", currentDids: [])
                    }
                    walDevices.append(contentsOf: parsed)
                }
            }
            if !walDevices.isEmpty {
                return walDevices
            }
        }

        guard let magic = "bplist00".data(using: .ascii) else { return [] }
        var searchRange = data.startIndex..<data.endIndex
        var found: [MiFitnessDevice] = []
        var attempts = 0

        while attempts < 12, let range = data.range(of: magic, in: searchRange) {
            attempts += 1
            let end = min(data.endIndex, range.lowerBound + 65_536)
            let slice = data.subdata(in: range.lowerBound..<end)
            if let resolved = decodeBPListNSKeyedArchive(slice) {
                var parsed = extractDevices(from: resolved, region: "wal", currentDids: [])
                if parsed.isEmpty {
                    parsed = extractDevicesFromObjectsPool(slice, region: "wal", currentDids: [])
                }
                found.append(contentsOf: parsed)
            }
            let nextStart = range.upperBound
            guard nextStart < data.endIndex else { break }
            searchRange = nextStart..<data.endIndex
        }
        return found
    }

    private static func priorityScore(for url: URL) -> Int {
        let lower = url.path.lowercased()
        var score = 0
        if lower.contains("miwdatalog") || lower.contains("databaserecord") { score += 80 }
        if lower.contains("deviceconfig") { score += 70 }
        if lower.contains("database") { score += 50 }
        if lower.contains(".db-wal") || lower.contains(".db") { score += 25 }
        return score
    }

    private static func extractSearchableText(from data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8), !utf8.isEmpty {
            return utf8
        }
        var asciiBytes: [UInt8] = []
        asciiBytes.reserveCapacity(data.count)
        for byte in data {
            asciiBytes.append((byte >= 0x20 && byte <= 0x7E) ? byte : 0x20)
        }
        return String(bytes: asciiBytes, encoding: .ascii) ?? ""
    }

    static func parseText(_ text: String, sourceFileName: String) -> MiFitnessDeviceProfile? {
        var foundName: String?
        var foundMac: String?
        var foundAuthKey: String?
        var foundModel: String?

        if let data = text.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            foundName = (json["name"] as? String) ?? (json["model"] as? String) ?? (json["deviceName"] as? String)
            foundMac = (json["mac"] as? String) ?? (json["macAddress"] as? String) ?? (json["address"] as? String)
            foundAuthKey = (json["encryptKey"] as? String) ?? (json["authKey"] as? String) ?? (json["auth_key"] as? String) ?? (json["token"] as? String)
        }

        if foundAuthKey == nil {
            foundAuthKey = firstMatch(
                in: text,
                pattern: #"(?i)(?:encrypt[_-]?key|auth[_-]?key|secret[_-]?key|token)\s*[\"']?\s*[:=]\s*[\"']?([0-9A-F]{32})[\"']?"#,
                captureGroup: 1
            )
        }
        if foundMac == nil {
            foundMac = firstMatch(in: text, pattern: #"(?i)\b([0-9A-F]{2}:[0-9A-F]{2}:[0-9A-F]{2}:[0-9A-F]{2}:[0-9A-F]{2}:[0-9A-F]{2})\b"#)
        }
        if foundName == nil {
            foundName = firstMatch(in: text, pattern: #"(?i)(Xiaomi\s+Smart\s+Band\s+10|Mi\s+Band\s+10|Smart\s+Band\s+\d+)"#)
        }
        if foundModel == nil {
            foundModel = firstMatch(in: text, pattern: #"(?i)(miwear\.watch\.[a-z0-9]+)"#)
        }

        guard foundAuthKey != nil || foundMac != nil || foundModel != nil else { return nil }

        let finalName: String
        if let name = foundName, let model = foundModel {
            finalName = "\(name) (\(model))"
        } else {
            finalName = foundName ?? foundModel ?? "Mi Band 10"
        }

        return MiFitnessDeviceProfile(
            name: finalName,
            macAddress: foundMac?.uppercased() ?? "",
            authKeyHex: foundAuthKey?.lowercased() ?? "",
            peripheralIDString: nil,
            sourceFileName: sourceFileName,
            importedAt: Date()
        )
    }

    private static func firstMatch(in text: String, pattern: String, captureGroup: Int = 0) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              captureGroup < match.numberOfRanges,
              let captureRange = Range(match.range(at: captureGroup), in: text)
        else {
            return nil
        }
        return String(text[captureRange])
    }
}
