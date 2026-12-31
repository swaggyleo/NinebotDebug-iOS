import XCTest
@testable import NinebotDebug

final class FirmwareUpdatesTests: XCTestCase {
    private func temporaryStore() throws -> FirmwareDownloadStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return FirmwareDownloadStore(directory: directory)
    }

    // The store reconciles names and receipts. Payload validation belongs to FirmwareFiles.install.
    private func cache(_ digest: String, in store: FirmwareDownloadStore) throws {
        try Data([1]).write(to: store.directory.appendingPathComponent(digest))
    }

    private func entry(_ kind: String, version: String, hash: String,
                       profile: FirmwareProfile = .mmax2, history: Bool = false) -> FirmwareEntry {
        let market = kind.hasPrefix("mmax2TftMarket8")
        return FirmwareEntry(profile: profile.rawValue, kind: kind, version: version, build: market ? 157 : nil,
                             label: "Catalog \(kind)", thirdParty: market, history: history,
                             revision: String(repeating: "a", count: 40), file: "\(kind).bin", size: 1024,
                             sha256: hash, plainSHA256: kind == "disStock" || kind.hasPrefix("lightingFirmware") ? String(repeating: "e", count: 64) : nil,
                             deltaBase: nil)
    }

    func testDISNoticeSurvivesSkippedCatalogsAndRestartUntilCacheIsDeleted() throws {
        let store = try temporaryStore()
        let old = entry("disStock", version: "6.4.1", hash: String(repeating: "a", count: 64))
        let new = entry("disStock", version: "6.4.4", hash: String(repeating: "b", count: 64))
        try cache(old.sha256, in: store)
        let original = FirmwareIndex(schema: 1, generation: 1, entries: [old])
        XCTAssertTrue(store.updates(in: original, preferredProfile: .mmax2, installed: old).isEmpty)

        let latest = FirmwareIndex(schema: 1, generation: 4, entries: [new])
        let reopened = FirmwareDownloadStore(directory: store.directory)
        let updates = reopened.updates(in: latest, preferredProfile: .f2z110)
        XCTAssertEqual(updates, [FirmwareUpdate(downloaded: FirmwareDownload(old), target: new)])
        XCTAssertEqual(updates.first?.change, "v6.4.1 → v6.4.4")
        // Checking the catalog must neither remove the old BIN nor download the new one.
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.appendingPathComponent(new.sha256).path))
        try FileManager.default.removeItem(at: store.directory.appendingPathComponent(old.sha256))
        XCTAssertTrue(reopened.updates(in: latest, preferredProfile: .mmax2).isEmpty)
    }

    func testSameVersionTFTUsesDigestAndStopsNotifyingWhenNewFileExists() throws {
        let store = try temporaryStore()
        let old = entry("tftStock", version: "2.6.2", hash: String(repeating: "a", count: 64))
        let new = entry("tftStock", version: old.version, hash: String(repeating: "b", count: 64))
        try cache(old.sha256, in: store)
        let original = FirmwareIndex(schema: 1, generation: 1, entries: [old])
        XCTAssertTrue(store.updates(in: original, preferredProfile: .mmax2).isEmpty)
        let latest = FirmwareIndex(schema: 1, generation: 2, entries: [new])
        let updates = store.updates(in: latest, preferredProfile: .mmax2)
        XCTAssertEqual(updates, [FirmwareUpdate(downloaded: FirmwareDownload(old), target: new)])
        XCTAssertTrue(try XCTUnwrap(updates.first).change.contains("aaaaaaaa → bbbbbbbb"))
        try cache(new.sha256, in: store)
        XCTAssertTrue(store.updates(in: latest, preferredProfile: .mmax2, installed: new).isEmpty)
    }

    func testNoNoticeForMissingUnknownOrUnchangedFiles() throws {
        let store = try temporaryStore()
        let old = entry("disStock", version: "6.4.1", hash: String(repeating: "a", count: 64))
        let new = entry("disStock", version: "6.4.4", hash: old.sha256)
        let original = FirmwareIndex(schema: 1, generation: 1, entries: [old])
        let latest = FirmwareIndex(schema: 1, generation: 2, entries: [new])
        XCTAssertTrue(store.updates(in: original, preferredProfile: .mmax2).isEmpty)
        try cache(String(repeating: "c", count: 64), in: store)
        XCTAssertTrue(store.updates(in: original, preferredProfile: .mmax2, installed: old).isEmpty)
        try cache(old.sha256, in: store)
        XCTAssertTrue(store.updates(in: original, preferredProfile: .mmax2, installed: old).isEmpty)
        XCTAssertTrue(store.updates(in: latest, preferredProfile: .mmax2).isEmpty)
        XCTAssertEqual(new.displayName, new.label)
    }

    func testSharedFileHasOneOwnerAndExplicitInstallTakesPriority() throws {
        let store = try temporaryStore()
        let hash = String(repeating: "a", count: 64)
        let first = entry("disStock", version: "1", hash: hash, profile: .f2z110)
        let second = entry("disStock", version: "1", hash: hash)
        let nextFirst = entry("disStock", version: "2", hash: String(repeating: "b", count: 64), profile: .f2z110)
        let nextSecond = entry("disStock", version: "2", hash: String(repeating: "c", count: 64))
        let original = FirmwareIndex(schema: 1, generation: 1, entries: [first, second])
        let latest = FirmwareIndex(schema: 1, generation: 2, entries: [nextFirst, nextSecond])
        try cache(hash, in: store)
        XCTAssertTrue(store.updates(in: original, preferredProfile: .mmax2).isEmpty)
        XCTAssertEqual(store.updates(in: latest, preferredProfile: .f2z110).map(\.target), [nextSecond])
        XCTAssertTrue(store.updates(in: original, preferredProfile: .mmax2, installed: first).isEmpty)
        XCTAssertEqual(store.updates(in: latest, preferredProfile: .mmax2).map(\.target), [nextFirst])
    }

    func testChoosingHistoryDoesNotOfferAnImmediateUpgradeButTracksItsRevisions() throws {
        let store = try temporaryStore()
        let selected = entry("lightingFirmwareV12", version: "601", hash: String(repeating: "b", count: 64), history: true)
        let current = entry("lightingFirmwareV14", version: "601", hash: String(repeating: "d", count: 64))
        let revised = entry("lightingFirmwareV12", version: "601", hash: String(repeating: "c", count: 64), history: true)
        try cache(selected.sha256, in: store)
        let first = FirmwareIndex(schema: 1, generation: 1, entries: [current, selected])
        XCTAssertTrue(store.updates(in: first, preferredProfile: .mmax2, installed: selected).isEmpty)
        let second = FirmwareIndex(schema: 1, generation: 2, entries: [current, revised])
        XCTAssertEqual(store.updates(in: second, preferredProfile: .mmax2).map(\.target), [revised])
    }

    func testCurrentPackageMovingToHistoryStillOffersSameOperationOnSameModel() throws {
        let store = try temporaryStore()
        let old = entry("disStock", version: "1", hash: String(repeating: "a", count: 64))
        let history = entry("disStock", version: "1", hash: old.sha256, history: true)
        let other = entry("disStock", version: "2", hash: String(repeating: "c", count: 64), profile: .f2z110)
        let otherBoard = entry("tftStock", version: "2", hash: String(repeating: "d", count: 64))
        let current = entry("disStock", version: "2", hash: String(repeating: "b", count: 64))
        try cache(old.sha256, in: store)
        let first = FirmwareIndex(schema: 1, generation: 1, entries: [old])
        XCTAssertTrue(store.updates(in: first, preferredProfile: .mmax2, installed: old).isEmpty)
        let partial = FirmwareIndex(schema: 1, generation: 2, entries: [history, other, otherBoard])
        XCTAssertTrue(store.updates(in: partial, preferredProfile: .f2z110).isEmpty)
        let next = FirmwareIndex(schema: 1, generation: 3, entries: partial.entries + [current])
        XCTAssertEqual(store.updates(in: next, preferredProfile: .f2z110).map(\.target), [current])
    }

    func testMarket15604MigrationKeepsSeparateBranchesAndRespectsEdition() throws {
        let store = try temporaryStore()
        let old262 = "81b626308328e52b78756969a5ca29cb9367a3dda4d52bdad2914a83e21b59a1"
        let old257 = "f72651b6acc830cf31785d966dc019de724b17838a20a215bab5065c1b9972d4"
        try cache(old262, in: store)
        try cache(old257, in: store)
        let current = entry("mmax2TftMarket8_262", version: "2.6.2", hash: String(repeating: "b", count: 64))
        let reference = entry("mmax2TftMarket8_257", version: "2.5.17", hash: String(repeating: "c", count: 64),
                              history: true)
        XCTAssertEqual(current.displayName, "MMAX2 110P TFT 2.6.2 主题固件")
        XCTAssertEqual(reference.displayName, "MMAX2 110P TFT 2.5.17 主题固件")
        let index = FirmwareIndex(schema: 1, generation: 15605, entries: [current, reference])
        let updates = store.updates(in: index, preferredProfile: .f2z110)
        #if THEME_STORE && !NTM_LOCAL
        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(updates.first { $0.downloaded.sha256 == old262 }?.target, current)
        XCTAssertEqual(updates.first { $0.downloaded.sha256 == old257 }?.target, reference)
        try cache(current.sha256, in: store)
        XCTAssertEqual(store.updates(in: index, preferredProfile: .mmax2, installed: current).map(\.target), [reference])
        #else
        XCTAssertTrue(updates.isEmpty)
        XCTAssertNil(index.updateTarget(for: FirmwareDownload(reference, cachedHash: old257)))
        XCTAssertNil(index.updateTarget(for: FirmwareDownload(current, cachedHash: old262)))
        #endif
    }
}
