import Foundation

/// The index can revise a package within an existing vehicle/operation pair.
/// It never defines a write route, unlocks a new vehicle or supplies a URL.
struct FirmwareEntry: Codable, Identifiable, Equatable {
    struct Source: Codable, Equatable {
        let file: String
        let size: Int
        let sha256: String
    }
    let profile: String
    let kind: String
    let version: String
    let build: Int?
    let label: String
    let thirdParty: Bool
    let history: Bool
    let revision: String
    let file: String
    let size: Int
    let sha256: String
    let plainSHA256: String?
    let deltaBase: Source?

    var id: String { profile + "/" + kind + "/" + sha256 }
    var isBase: Bool { kind == "lightingBase" }
    var isMarket: Bool { kind == "mmax2TftMarket8_257" || kind == "mmax2TftMarket8_262" }
    var displayName: String { isMarket ? "MMAX2 110P TFT \(version) 主题固件" : label }
    var writeKind: WriteKind? { WriteKind(rawValue: kind) }
    var isTFT: Bool { !isBase && plainSHA256 == nil }
    var family: String { Self.family(for: kind) }
    static func family(for kind: String) -> String {
        switch kind {
        case "mmax2TftReference": return "tftStock"
        case "mmax2TftCardToggle": return "mmax2TftCardToggle262"
        case "mmax2TftMarket8_257": return "mmax2TftMarket8_262"
        case "lightingFirmware", "lightingFirmwareV12", "lightingFirmwareV13": return "lightingFirmwareV14"
        default: return kind
        }
    }
    var asset: FirmwareAsset {
        let storage: FirmwareAsset.Storage
        if isBase { storage = .verificationOnly }
        else if let plainSHA256 { storage = .plainDIS(sha256: plainSHA256) }
        else { storage = .encryptedTFT }
        return FirmwareAsset(fileName: file, sha256: sha256, storage: storage, size: size, label: label,
                             thirdParty: thirdParty, tftVersion: isTFT ? version : nil)
    }
    var source: Source {
        deltaBase ?? Source(file: asset.bundledFileName, size: size - (plainSHA256 == nil ? 0 : 4),
                            sha256: plainSHA256 ?? sha256)
    }
    var path: String { "Resources/" + (isMarket ? "Market8/" : "Firmware/") + source.file }
    var isVisible: Bool {
        #if THEME_STORE && !NTM_LOCAL
        return true
        #else
        return !isMarket
        #endif
    }

    func validate() throws {
        let invalid = BLEError.message("固件目录条目无效，请检查车型、文件与版本。")
        guard let target = FirmwareProfile(rawValue: profile),
              file.hasSuffix(".bin"), size > 4,
              FirmwareDownloadClient.valid(revision: revision, path: "Resources/Firmware/" + file, size: size, sha256: sha256),
              FirmwareDownloadClient.valid(revision: revision, path: path, size: source.size, sha256: source.sha256),
              !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, label.count <= 180, !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              version.count <= 32,
              (version.isEmpty && target == .mmax110mk2 && kind == "disStock") ||
                (!version.isEmpty && version.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
                    !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
                }),
              build.map({ $0 > 0 }) ?? true else { throw invalid }

        if let plainSHA256 {
            guard size.isMultiple(of: 8),
                  FirmwareDownloadClient.valid(revision: revision, path: "Resources/Firmware/" + asset.bundledFileName,
                                               size: size - 4, sha256: plainSHA256) else { throw invalid }
            guard FirmwareDeltas.base(for: asset.bundledFileName) == deltaBase?.file else { throw invalid }
        } else if deltaBase != nil { throw invalid }

        if isBase {
            guard target == .f2z110max, file == F2ZLightingGenerator.baseName,
                  sha256 == F2ZLightingGenerator.baseHash, size == 430_156, plainSHA256 == nil, !history else { throw invalid }
            return
        }
        guard sha256 != F2ZLightingGenerator.baseHash, file != F2ZLightingGenerator.baseName else { throw invalid }
        _ = try FirmwareCatalog.externalFirmwareLabel(sha256: sha256, isTFT: isTFT)
        let original: FirmwareAsset
        if isMarket {
            guard target == .mmax2, isTFT, thirdParty, build != nil,
                  version == (kind.hasSuffix("_257") ? "2.5.17" : "2.6.2") else { throw invalid }
            original = kind.hasSuffix("_257") ? FirmwareCatalog.mmax2TftMarket8_257 : FirmwareCatalog.mmax2TftMarket8_262
        } else {
            guard let writeKind, let allowed = writeKind.bundledAsset(for: target),
                  writeKind.isTFT == isTFT, allowed.storage != .verificationOnly else { throw invalid }
            original = allowed
        }
        // Never reclassify a known package, even if a future manifest accidentally swaps two roles.
        if let known = FirmwareCatalog.market8Assets.first(where: { $0.sha256 == sha256 }) {
            guard isMarket, known.tftVersion == version, known.size == size else { throw invalid }
        } else if FirmwareIndex.knownHashes.contains(sha256) {
            let knownVersion = target == .fz330 && isTFT ? "2.5.15" : original.tftVersion
            guard original.sha256 == sha256, original.storage == asset.storage, original.size == size,
                  knownVersion == nil || knownVersion == version else { throw invalid }
        }
        guard !original.thirdParty || thirdParty else { throw invalid }
        if target == .mmax2, isTFT, !isMarket {
            guard (kind == "mmax2TftReference" || kind == "mmax2TftCardToggle") == (version == "2.5.17") else { throw invalid }
        }
    }

    /// A delta's source is checked separately. Cache a complete, independent copy of
    /// each requested plain DIS so deleting its stock entry cannot break offline use.
    func payload(from bytes: Data) throws -> Data {
        guard bytes.count == source.size, sha256Hex(bytes) == source.sha256 else {
            throw BLEError.message("下载文件大小或 SHA-256 不符，未替换本地固件。")
        }
        let data: Data
        if let deltaBase {
            guard let full = FirmwareDeltas.rebuild(asset.bundledFileName, expectedSize: size - 4,
                                                    readBase: { $0 == deltaBase.file ? bytes : nil }) else {
                throw BLEError.message("增量固件还原失败，未替换本地固件。")
            }
            data = full
        } else { data = bytes }
        _ = try FirmwareCatalog.verifiedBIN(asset, data: data)
        return data
    }
}

struct FirmwareIndex: Codable, Equatable {
    let schema: Int
    let generation: Int
    let entries: [FirmwareEntry]

    static let knownHashes = Set(FirmwareProfile.allCases.flatMap { FirmwareCatalog.assets(for: $0) }.map(\.sha256))

    func entries(for profile: FirmwareProfile) -> [FirmwareEntry] {
        entries.filter { $0.isVisible && $0.profile == profile.rawValue }
    }

    func latest(for entry: FirmwareEntry) -> FirmwareEntry? {
        entries.first { $0.isVisible && !$0.history && $0.profile == entry.profile && $0.family == entry.family }
    }

    /// Never turn a swipe on a 2.5.17 reference image into a hardware branch change.
    func updateTarget(for entry: FirmwareEntry) -> FirmwareEntry? {
        updateTarget(for: FirmwareDownload(entry, pinHistory: false))
    }

    func updateTarget(for old: FirmwareDownload) -> FirmwareEntry? {
        let matches = entries.filter { $0.isVisible && $0.profile == old.profile && $0.isTFT == old.isTFT }
        if old.pinnedVersion || old.kind == "mmax2TftReference" || old.kind == "mmax2TftCardToggle" ||
            old.kind == "mmax2TftMarket8_257" || old.kind == "mmax2TftMarket8_262" {
            return matches.filter { $0.kind == old.kind && $0.version == old.version }
                .max { ($0.build ?? 0) < ($1.build ?? 0) }
        }
        return matches.first { !$0.history && $0.family == FirmwareEntry.family(for: old.kind) }
    }

    static func decode(_ bytes: Data, current: FirmwareIndex? = nil) throws -> FirmwareIndex {
        let value = try JSONDecoder().decode(FirmwareIndex.self, from: bytes)
        guard value.schema == 1, value.generation > 0, (1...1024).contains(value.entries.count) else {
            throw BLEError.message("固件目录格式不受支持。")
        }
        if let current {
            guard value.generation > current.generation || value == current else {
                throw BLEError.message("目录版本过旧或版本号冲突，已保留现有目录。")
            }
            if value == current { return current }
        }
        var ids = Set<String>(), latest = Set<String>()
        var roles = [String: String]()
        var sources = [String: FirmwareEntry.Source]()
        let previous = Dictionary(grouping: current?.entries ?? [], by: \.sha256)
        for item in value.entries {
            try item.validate()
            if let matches = previous[item.sha256] {
                guard matches.contains(where: {
                    $0.profile == item.profile && $0.kind == item.kind && $0.version == item.version &&
                    $0.size == item.size && $0.plainSHA256 == item.plainSHA256 &&
                    (!$0.thirdParty || item.thirdParty)
                }) else {
                    throw BLEError.message("已知固件的车型、用途或校验信息发生冲突。")
                }
            }
            let key = item.profile + "/" + item.family
            let pin = item.revision + "/" + item.path
            guard sources[pin].map({ $0 == item.source }) ?? true,
                  ids.insert(item.id).inserted, item.history || latest.insert(key).inserted,
                  roles[item.sha256].map({ $0 == item.kind }) ?? true else {
                throw BLEError.message("固件目录存在重复版本或冲突的用途。")
            }
            sources[pin] = item.source
            roles[item.sha256] = item.kind
        }
        let required = current?.entries.filter { !$0.history }.map { $0.profile + "/" + $0.family } ?? []
        guard required.allSatisfy(latest.contains), value.entries.allSatisfy({ latest.contains($0.profile + "/" + $0.family) }),
              FirmwareProfile.allCases.allSatisfy({ latest.contains($0.rawValue + "/disStock") }),
              latest.contains(FirmwareProfile.f2z110max.rawValue + "/lightingBase") else {
            throw BLEError.message("固件目录不完整，已保留现有目录。")
        }
        return value
    }

    static func local() -> FirmwareIndex {
        let seed = Bundle.main.url(forResource: "catalog", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }.flatMap { try? decode($0) }
        if let data = try? Data(contentsOf: FirmwareFiles.indexURL),
           let stored = try? decode(data, current: seed) { return stored }
        return seed ?? FirmwareIndex(schema: 1, generation: 0, entries: [])
    }
}

enum FirmwareFiles {
    private static let directory = FileManager.default.urls(for: .applicationSupportDirectory,
                                                            in: .userDomainMask)[0].appendingPathComponent("Firmware-v1")
    static let downloads = FirmwareDownloadStore(directory: directory)
    static var indexURL: URL { directory.appendingPathComponent("catalog.json") }

    private static func url(_ asset: FirmwareAsset) -> URL { directory.appendingPathComponent(asset.sha256) }

    private static func prepare() throws {
        var root = directory
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }

    static func saveIndex(_ data: Data) throws {
        try prepare()
        try data.write(to: indexURL, options: .atomic)
    }

    static func install(_ entry: FirmwareEntry, from bytes: Data) throws {
        try entry.validate()
        guard entry.isVisible else { throw BLEError.message("当前版本不支持该固件。") }
        let data = try entry.payload(from: bytes)
        try prepare()
        try data.write(to: url(entry.asset), options: .atomic)
    }

    static func remove(_ asset: FirmwareAsset) throws {
        try removeCached(sha256: asset.sha256)
    }

    static func hasCached(sha256: String) -> Bool {
        FirmwareDownloadClient.validDigest(sha256) &&
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(sha256).path)
    }

    static func removeCached(sha256: String) throws {
        guard FirmwareDownloadClient.validDigest(sha256) else { throw BLEError.message("无效的固件摘要。") }
        let path = directory.appendingPathComponent(sha256)
        if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
    }

    static func contains(_ asset: FirmwareAsset) -> Bool {
        FileManager.default.fileExists(atPath: url(asset).path) || fixture(asset.bundledFileName) != nil
    }

    static func read(_ asset: FirmwareAsset) -> Data? {
        if let data = try? Data(contentsOf: url(asset)) { return data }
        return fixture(asset.bundledFileName)
    }

    static func fixture(_ name: String) -> Data? {
        #if DEBUG
        guard let tests = Bundle.allBundles.first(where: { $0.bundleURL.pathExtension == "xctest" }) else { return nil }
        func direct(_ file: String) -> Data? {
            #if THEME_STORE && !NTM_LOCAL
            if let url = tests.url(forResource: file, withExtension: nil, subdirectory: "Market8") {
                return try? Data(contentsOf: url)
            }
            #endif
            guard let url = tests.url(forResource: file, withExtension: nil, subdirectory: "Firmware") else { return nil }
            return try? Data(contentsOf: url)
        }
        if let directData = direct(name) { return directData }
        guard name.hasSuffix(".fw"), let size = FirmwareCatalog.expectedPlainSize(name) else { return nil }
        return FirmwareDeltas.rebuild(name, expectedSize: size, readBase: direct)
        #else
        return nil
        #endif
    }
}
