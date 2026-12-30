import AppKit
import SQLite3
import XCTest

@testable import PinKit

@MainActor final class HistoryRepairTests: XCTestCase {
  private func folder() throws -> URL {
    let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: path) }
    return path
  }

  private func legacy() async throws -> (file: URL, folder: URL, image: Clip, id: String) {
    let file = try folder().appending(path: "library.sqlite")
    let db = HistoryStore(url: file)
    let image = try sampleClip(width: 1240)
    try await db.record(.text("kept"))
    try await db.record(image)
    let rows = try await db.list()
    let photo = try XCTUnwrap(rows.first)
    try await db.star(photo)
    try await db.indexCapture(photo.id, text: "车票编号")
    let dir = try XCTUnwrap(
      FileManager.default.contentsOfDirectory(
        at: HistoryAssets(database: file).root, includingPropertiesForKeys: nil
      ).first)
    let sql = try HistoryDatabase(file.path)
    for command in [
      "DROP TRIGGER remove_short", "DROP TABLE short_search", "DROP TABLE image_sizes",
      "DROP INDEX by_directory", "DROP TABLE body_offsets", "PRAGMA user_version=2",
    ] {
      try sql.execute(command)
    }
    return (file, dir, image, photo.id)
  }

  func testMigrationRegeneratesBothSizesAndRetainsOCRAndFavorite() async throws {
    let item = try await legacy()
    let small = item.folder.appending(path: "100")
    let large = item.folder.appending(path: "620")
    try FileManager.default.removeItem(at: small)
    try Data("bad preview".utf8).write(to: large)
    let db = HistoryStore(url: item.file)
    let rows = try await db.list()
    XCTAssertEqual(rows.count, 2)
    XCTAssertFalse(rows[0].unavailable)
    XCTAssertTrue(rows[0].star)
    let original = try await db.clip(item.id)
    XCTAssertEqual(original.data, item.image.data)
    XCTAssertEqual(original.recognized, "车票编号")
    let hits = try await db.search("车票", in: rows)
    XCTAssertEqual(hits[item.id]?.rank, .literal)
    let normalBytes = try await db.usage().media
    for size in [100, 620] {
      let url = item.folder.appending(path: String(size))
      XCTAssertEqual(try Clip(kind: .image, data: Data(contentsOf: url)).image().width, size)
      try FileManager.default.removeItem(at: url)
      let preview = try await db.thumbnail(item.id, size: size)
      XCTAssertEqual(preview.width, size)
      XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
    let repaired = try await db.usage().media
    XCTAssertEqual(repaired, normalBytes)
  }

  func testMissingImageAndMissingFolderDoNotBlockMigrationOrNewWrites() async throws {
    for name in ["original", "folder", "damaged", "same-size-corruption"] {
      let item = try await legacy()
      let original = item.folder.appending(path: "original")
      if name == "same-size-corruption" {
        try Data(repeating: 0, count: item.image.data.count).write(to: original)
      } else if name == "damaged" {
        try Data("bad".utf8).write(to: original)
      } else {
        try FileManager.default.removeItem(at: name == "folder" ? item.folder : original)
      }
      let db = HistoryStore(url: item.file)
      let rows = try await db.list()
      XCTAssertEqual(rows.count, 2)
      XCTAssertTrue(rows[0].unavailable)
      XCTAssertTrue(rows[0].star)
      XCTAssertEqual(rows[1].title, "kept")
      do {
        _ = try await db.clip(item.id)
        XCTFail("Unexpected original")
      } catch HistoryError.unavailable {}
      if name != "folder" {
        let preview = try await db.thumbnail(item.id, size: 100)
        XCTAssertEqual(preview.width, 100)
      }
      let photo = try sampleClip(width: 1100)
      try await db.record(photo)
      try await db.record(.text("new"))
      let saved = try await HistoryStore(url: item.file).list()
      XCTAssertEqual(saved.count, 4)
      XCTAssertEqual(saved[0].title, "new")
      XCTAssertTrue(saved[2].unavailable)
      XCTAssertEqual(saved[2].id, item.id)
      XCTAssertEqual(saved[2].preview, "车票编号")
      try await db.discardUnavailable(saved[2])
      let remaining = try await db.list()
      XCTAssertEqual(remaining.count, 3)
      XCTAssertFalse(remaining.contains { $0.id == item.id })
    }
  }

  func testInvalidRecordDoesNotCopyAndRemovalRequiresConfirmation() async throws {
    let item = try await legacy()
    let url = item.folder.appending(path: "original")
    try FileManager.default.removeItem(at: url)
    let board = TestBoard()
    board.external("untouched")
    let store = HistoryStore(url: item.file)
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    let history = HistoryService(defaults: defaults, clipboard: Clipboard(board), store: store)
    let model = HistoryModel(history: history, pins: PinBoard(clipboard: history.clipboard))
    defer {
      model.close()
      history.stop()
      defaults.removePersistentDomain(forName: name)
    }
    await model.load()
    let broken = try XCTUnwrap(model.current)
    await model.act(.copy, on: broken)
    XCTAssertEqual(model.error, HistoryError.unavailable.localizedDescription)
    XCTAssertEqual(board.text, "untouched")
    XCTAssertEqual(board.writes, 0)
    await model.act(.discard, on: broken)
    await model.act(.remove, on: broken)
    XCTAssertEqual(model.discardRequest?.id, item.id)
    XCTAssertEqual(model.results.count, 2)
    model.filter = .stars
    XCTAssertNil(model.discardRequest)
    await model.act(.remove, on: broken)
    try item.image.data.write(to: url)
    await model.act(.discard, on: broken)
    XCTAssertEqual(model.error, HistoryError.restored.localizedDescription)
    let restored = try await store.clip(item.id)
    XCTAssertEqual(restored.data, item.image.data)
    try FileManager.default.removeItem(at: url)
    await model.act(.remove, on: broken)
    await model.act(.discard, on: broken)
    let kept = try await store.list()
    XCTAssertEqual(kept.map(\.title), ["kept"])
  }

  func testInvalidBodyDoesNotPreventOtherItemsBeingReindexed() async throws {
    let item = try await legacy()
    let sql = try HistoryDatabase(item.file.path)
    try sql.execute(
      "UPDATE bodies SET payload=x'ffffffff' WHERE seq IN (SELECT seq FROM clips WHERE kind=0)")
    let db = HistoryStore(url: item.file)
    let rows = try await db.list()
    XCTAssertTrue(rows[1].unavailable)
    XCTAssertTrue(rows[0].star)
    let original = try await db.clip(item.id)
    XCTAssertEqual(original.data, item.image.data)
    try await db.record(.text("kept"))
    let saved = try await db.list()
    XCTAssertEqual(saved.first?.title, "kept")
    XCTAssertFalse(saved[0].unavailable)
  }

  func testRecentImageDisappearingDoesNotPoisonDeduplication() async throws {
    let file = try folder().appending(path: "history.sqlite")
    let db = HistoryStore(url: file)
    let image = try sampleClip()
    let id = try await db.record(image)
    let key = try XCTUnwrap(id)
    _ = try await db.clip(key)
    let dir = try XCTUnwrap(
      FileManager.default.contentsOfDirectory(
        at: HistoryAssets(database: file).root, includingPropertiesForKeys: nil
      ).first)
    try FileManager.default.removeItem(at: dir)
    let next = try await db.record(image)
    XCTAssertNotEqual(next, key)
    let rows = try await db.list()
    XCTAssertEqual(rows.map(\.unavailable), [false, true])
    let copy = try await db.clip(rows[0].id)
    XCTAssertEqual(copy.data, image.data)
  }
}

extension HistoryRepairTests {
  func testBlockedPreviewDestinationDoesNotPreventOtherRepairsOrWrites() async throws {
    let item = try await legacy()
    let badPath = item.folder.appending(path: "100")
    let big = item.folder.appending(path: "620")
    try FileManager.default.removeItem(at: badPath)
    try FileManager.default.createDirectory(at: badPath, withIntermediateDirectories: false)
    try FileManager.default.removeItem(at: big)
    let store = HistoryStore(url: item.file)
    let rows = try await store.list()
    XCTAssertEqual(rows.count, 2)
    XCTAssertFalse(rows[0].unavailable)
    XCTAssertTrue(FileManager.default.fileExists(atPath: big.path))
    let small = try await store.thumbnail(item.id, size: 100)
    XCTAssertEqual(small.width, 100)
    let original = try await store.clip(item.id)
    XCTAssertEqual(original.data, item.image.data)
    try await store.record(.text("after migration"))
    let saved = try await store.list()
    XCTAssertEqual(saved.first?.title, "after migration")
  }

  func testUnreadableImageDirectoryIsIsolatedAndRecoversOnReopen() async throws {
    let item = try await legacy()
    let files = FileManager.default
    try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: item.folder.path)
    defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.folder.path) }
    let db = HistoryStore(url: item.file)
    let rows = try await db.list()
    XCTAssertEqual(rows.count, 2)
    XCTAssertTrue(rows[0].star)
    try await db.record(.text("safe"))
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.folder.path)
    let fresh = HistoryStore(url: item.file)
    let all = try await fresh.list()
    XCTAssertEqual(all.count, 3)
    XCTAssertFalse(all[1].unavailable)
    let recovered = try await fresh.clip(item.id)
    XCTAssertEqual(recovered.data, item.image.data)
  }
}
