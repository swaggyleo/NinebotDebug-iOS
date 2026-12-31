import XCTest
@testable import NinebotDebug

final class FirmwareIndexTests: XCTestCase {
    private func seed() throws -> FirmwareIndex {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json"))
        return try FirmwareIndex.decode(Data(contentsOf: url))
    }

    private func editing(_ entry: FirmwareEntry, _ changes: [String: Any]) throws -> FirmwareEntry {
        let data = try JSONEncoder().encode(entry)
        var row = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        row.merge(changes) { _, new in new }
        return try JSONDecoder().decode(FirmwareEntry.self, from: JSONSerialization.data(withJSONObject: row))
    }

    private func encode(_ entries: [FirmwareEntry], generation: Int, schema: Int = 1) throws -> Data {
        try JSONEncoder().encode(FirmwareIndex(schema: schema, generation: generation, entries: entries))
    }

    func testRejectsMalformedAndIncompleteCatalogs() throws {
        let entries = try seed().entries
        XCTAssertThrowsError(try FirmwareIndex.decode(Data("{}".utf8)))
        XCTAssertThrowsError(try FirmwareIndex.decode(encode(entries, generation: 1, schema: 2)))
        XCTAssertThrowsError(try FirmwareIndex.decode(encode(entries, generation: 0)))
        XCTAssertThrowsError(try FirmwareIndex.decode(encode([], generation: 1)))
        XCTAssertThrowsError(try FirmwareIndex.decode(encode(entries + [entries[0]], generation: 1)))
        for removed in ["disStock", "lightingBase", "lightingFirmwareV14"] {
            let incomplete = entries.filter { $0.kind != removed }
            XCTAssertThrowsError(try FirmwareIndex.decode(encode(incomplete, generation: 1)), removed)
        }
    }

    func testCannotChangeSourceOrReassignKnownImages() throws {
        let index = try seed()
        let stock = try XCTUnwrap(index.entries(for: .mmax2).first { $0.kind == "tftStock" && !$0.history })
        let market = try XCTUnwrap(index.entries.first { $0.isMarket && !$0.history })
        let delta = try XCTUnwrap(index.entries.first { $0.deltaBase != nil })
        let base = try XCTUnwrap(index.entries.first { $0.isBase })
        let bad: [[String: Any]] = [
            ["revision": "main"], ["file": "../other.bin"], ["size": Int.max], ["label": "A\nB"],
            ["version": ""], ["version": "1..3"], ["version": "5."], ["label": "  "],
            ["profile": "unknown"], ["profile": FirmwareProfile.f2z110.rawValue], ["kind": "customTFT"],
            ["kind": "disStock"], ["version": "2.5.17"], ["sha256": F2ZLightingGenerator.baseHash],
            ["sha256": FirmwareCatalog.mmax2TftMarket8_262.sha256, "size": FirmwareCatalog.mmax2TftMarket8_262.size],
            ["sha256": "118da1b5c89878569c3b4229da0189fb0aa76cfa2024732cd48f87e06ab3772b"]
        ]
        for fields in bad {
            let item = try editing(stock, fields)
            XCTAssertThrowsError(try item.validate(), "\(fields)")
        }
        // A newly published digest is pinned by the current index, even on older clients.
        let reassigned = try editing(stock, ["sha256": market.sha256, "size": market.size])
        var rows = index.entries
        rows[try XCTUnwrap(rows.firstIndex(of: stock))] = reassigned
        XCTAssertThrowsError(try FirmwareIndex.decode(encode(rows, generation: index.generation + 1), current: index))
        XCTAssertThrowsError(try editing(market, ["thirdParty": false]).validate())
        XCTAssertThrowsError(try editing(market, ["profile": FirmwareProfile.f2z110.rawValue]).validate())
        XCTAssertThrowsError(try editing(base, ["history": true]).validate())
        let other = ["file": "other.fw", "size": delta.source.size, "sha256": delta.source.sha256] as [String: Any]
        XCTAssertThrowsError(try editing(delta, ["deltaBase": other]).validate())
    }

    func testGenerationMustAdvanceToChangeContent() throws {
        let seed = try seed()
        let bytes = try JSONEncoder().encode(seed)
        XCTAssertEqual(try FirmwareIndex.decode(bytes, current: seed), seed)
        var changed = seed.entries
        changed[0] = try editing(changed[0], ["label": "新标签"])
        XCTAssertThrowsError(try FirmwareIndex.decode(encode(changed, generation: seed.generation), current: seed))
        let newer = try FirmwareIndex.decode(encode(changed, generation: seed.generation + 1), current: seed)
        XCTAssertThrowsError(try FirmwareIndex.decode(bytes, current: newer))
    }

    func testNewVersionCanReplaceCurrentWithinSameRouteAndKeepHistory() throws {
        let seed = try seed()
        var rows = seed.entries
        let i = try XCTUnwrap(rows.firstIndex { $0.profile == FirmwareProfile.mmax2.rawValue && $0.kind == "tftStock" && !$0.history })
        let next = try editing(rows[i], [
            "revision": String(repeating: "a", count: 40), "file": "MMAX2_110P_TFT_v2.6.3_stock.bin",
            "sha256": String(repeating: "b", count: 64), "version": "2.6.3", "label": "MMAX2 110P TFT v2.6.3"
        ])
        rows.append(next)
        let generation = seed.generation + 1
        XCTAssertThrowsError(try FirmwareIndex.decode(encode(rows, generation: generation), current: seed))
        rows[i] = try editing(rows[i], ["history": true])
        let updated = try FirmwareIndex.decode(encode(rows, generation: generation), current: seed)
        XCTAssertEqual(updated.latest(for: rows[i]), next)
        XCTAssertTrue(updated.entries(for: .mmax2).contains(rows[i]))
        XCTAssertFalse(updated.entries(for: .f2z110).contains(next))
        rows[rows.count - 1] = try editing(next, ["version": "2.7.0"])
        XCTAssertThrowsError(try FirmwareIndex.decode(encode(rows, generation: generation + 1), current: updated))
    }

    func testVisibilityAndHistoryRespectProductAndVehicle() throws {
        let index = try seed()
        let all = FirmwareProfile.allCases.flatMap { index.entries(for: $0) }
        let market = index.entries.filter(\.isMarket)
        XCTAssertFalse(market.isEmpty)
        #if THEME_STORE && !NTM_LOCAL
        XCTAssertEqual(all.filter(\.isMarket).count, market.count)
        XCTAssertTrue(market.allSatisfy { $0.profile == FirmwareProfile.mmax2.rawValue && $0.writeKind != nil })
        #else
        XCTAssertFalse(all.contains(where: \.isMarket))
        XCTAssertTrue(market.allSatisfy { index.latest(for: $0) == nil })
        #endif
        for item in all {
            let latest = try XCTUnwrap(index.latest(for: item))
            XCTAssertEqual(latest.profile, item.profile)
            XCTAssertFalse(latest.history)
            XCTAssertEqual(latest == item, !item.history)
        }
        let old = try XCTUnwrap(all.first { $0.kind == "mmax2TftReference" })
        XCTAssertEqual(index.latest(for: old)?.kind, "tftStock")
        XCTAssertEqual(index.updateTarget(for: old)?.version, "2.5.17")
        let lights = try XCTUnwrap(all.first { $0.kind == "lightingFirmwareV12" })
        XCTAssertEqual(index.latest(for: lights)?.kind, "lightingFirmwareV14")
    }

    func testCatalogRefreshDropsSupersededBuildsWithoutSwitchingBranches() throws {
        let index = try seed()
        let versions = Set(index.entries.map { [$0.profile, $0.kind, $0.version] })
        XCTAssertEqual(versions.count, index.entries.count)
        let reference = try XCTUnwrap(index.entries.first { $0.isMarket && $0.version == "2.5.17" })
        XCTAssertTrue(reference.history)
        let previous = try editing(reference, [
            "build": try XCTUnwrap(reference.build) - 1, "sha256": String(repeating: "c", count: 64)
        ])
        let old = FirmwareIndex(schema: index.schema, generation: index.generation - 1,
                                entries: index.entries + [previous])
        let refreshed = try FirmwareIndex.decode(JSONEncoder().encode(index), current: old)
        XCTAssertFalse(refreshed.entries.contains(previous))
        #if THEME_STORE && !NTM_LOCAL
        XCTAssertEqual(refreshed.updateTarget(for: previous), reference)
        #else
        XCTAssertNil(refreshed.updateTarget(for: previous))
        #endif
    }

    func testMarket8UpdatesBothBranchesWithoutBundlingImages() throws {
        let current = try seed()
        let market = current.entries.filter(\.isMarket)
        XCTAssertEqual(market.count, 2)
        XCTAssertEqual(Set(market.map(\.version)), Set(["2.5.17", "2.6.2"]))
        let revised = try current.entries.map { entry -> FirmwareEntry in
            guard entry.isMarket else { return entry }
            XCTAssertEqual(entry.history, entry.version == "2.5.17")
            XCTAssertEqual(entry.path, "Resources/Market8/" + entry.file)
            XCTAssertEqual(entry.source.sha256, entry.sha256)
            XCTAssertNil(Bundle.main.url(forResource: entry.file, withExtension: nil))
            XCTAssertNil(Bundle.main.url(forResource: entry.file, withExtension: nil, subdirectory: "Market8"))
            let build = try XCTUnwrap(entry.build) + 1
            let file = "MMAX2_110P_TFT_v\(entry.version)_RAW\(build)_Market8.bin"
            return try editing(entry, ["file": file, "build": build, "sha256": sha256Hex(Data(file.utf8)),
                                       "revision": String(repeating: "a", count: 40)])
        }
        let refreshed = try FirmwareIndex.decode(encode(revised, generation: current.generation + 1), current: current)
        for old in market {
            XCTAssertFalse(refreshed.entries.contains(old))
            #if THEME_STORE && !NTM_LOCAL
            let next = try XCTUnwrap(refreshed.updateTarget(for: old))
            XCTAssertEqual(next.kind, old.kind)
            XCTAssertEqual(next.version, old.version)
            XCTAssertEqual(next.history, old.history)
            XCTAssertNotEqual(next.sha256, old.sha256)
            XCTAssertEqual(next, revised.first { $0.kind == old.kind })
            #else
            XCTAssertNil(refreshed.updateTarget(for: old))
            #endif
        }
    }

    func testValidDeltaSourceStillRequiresFinalPlaintextAndBINHashes() throws {
        let item = try XCTUnwrap(seed().entries.first { $0.deltaBase != nil })
        let url = try XCTUnwrap(Bundle(for: FirmwareIndexTests.self).url(forResource: item.source.file,
                                                                      withExtension: nil, subdirectory: "Firmware"))
        let bytes = try Data(contentsOf: url)
        for field in ["plainSHA256", "sha256"] {
            let wrong = try editing(item, [field: String(repeating: "0", count: 64)])
            XCTAssertEqual(wrong.source, item.source)
            XCTAssertThrowsError(try wrong.payload(from: bytes), field)
        }
    }

    func testCacheSurvivesBadReplacementAndCanBeRemoved() throws {
        let stock = try XCTUnwrap(seed().entries.first { $0.kind == "tftStock" && !$0.history })
        let data = Data(UUID().uuidString.utf8)
        let item = try editing(stock, ["file": "unit_test.bin", "size": data.count, "sha256": sha256Hex(data)])
        defer { try? FirmwareFiles.remove(item.asset) }
        XCTAssertFalse(FirmwareFiles.contains(item.asset))
        try FirmwareFiles.install(item, from: data)
        XCTAssertEqual(try FirmwareCatalog.load(item.asset), data)
        var damaged = data
        damaged[0] ^= 1
        XCTAssertThrowsError(try FirmwareFiles.install(item, from: damaged))
        XCTAssertEqual(try FirmwareCatalog.load(item.asset), data)
        try FirmwareFiles.remove(item.asset)
        XCTAssertFalse(FirmwareFiles.contains(item.asset))
        XCTAssertThrowsError(try FirmwareCatalog.load(item.asset))
    }

    func testAllFixturePayloadsAndCorruptSources() throws {
        let index = try seed()
        let bundle = Bundle(for: FirmwareIndexTests.self)
        var tested = Set<String>()
        var deltas = Set<String>()
        for item in index.entries where item.isVisible {
            let folder = item.isMarket ? "Market8" : "Firmware"
            guard let url = bundle.url(forResource: item.source.file, withExtension: nil, subdirectory: folder) else {
                // Only the old Market8 releases use files from previous Git commits.
                XCTAssertTrue(item.isMarket && item.history, "Missing fixture \(item.path)")
                continue
            }
            var bytes = try Data(contentsOf: url)
            XCTAssertEqual(bytes.count, item.source.size, item.file)
            XCTAssertEqual(sha256Hex(bytes), item.source.sha256, item.file)
            let payload = try item.payload(from: bytes)
            XCTAssertEqual(sha256Hex(payload), item.plainSHA256 ?? item.sha256, item.file)
            tested.insert(item.sha256)
            if item.deltaBase != nil { deltas.insert(item.sha256) }
            if item.isBase {
                XCTAssertEqual(item.asset.storage, .verificationOnly)
                XCTAssertEqual(item.sha256, F2ZLightingGenerator.baseHash)
            }
            bytes[0] ^= 1
            XCTAssertThrowsError(try item.payload(from: bytes), item.file)
        }
        XCTAssertTrue(tested.contains(F2ZLightingGenerator.baseHash))
        #if THEME_STORE && !NTM_LOCAL
        // The active catalog can replace the seed BIN without dropping its import checks.
        for seed in [FirmwareCatalog.mmax2TftMarket8_257, FirmwareCatalog.mmax2TftMarket8_262] {
            let active = try XCTUnwrap(index.entries.first { $0.isMarket && $0.version == seed.tftVersion })
            XCTAssertTrue(tested.contains(active.sha256))
            let cached = try FirmwareCatalog.load(seed)
            XCTAssertEqual(sha256Hex(cached), seed.sha256)
            XCTAssertNotEqual(active.sha256, seed.sha256)
            XCTAssertThrowsError(try active.payload(from: cached), active.file)
            tested.insert(seed.sha256)
        }
        #endif
        XCTAssertTrue(FirmwareIndex.knownHashes.isSubset(of: tested))
        XCTAssertEqual(deltas.count, 18)
    }
}
