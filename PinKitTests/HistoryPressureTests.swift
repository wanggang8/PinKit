import AppKit
import SQLite3
import XCTest

@testable import PinKit

@MainActor final class HistoryPressureTests: XCTestCase {
  private func database() -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    return root.appending(path: "library.sqlite")
  }

  func testChangingQueryDuringPageReadNeverCopiesTheWrongRow() async throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    let board = TestBoard()
    let store = HistoryStore(url: database())
    let service = HistoryService(defaults: defaults, clipboard: Clipboard(board), store: store)
    let model = HistoryModel(history: service, pins: PinBoard(clipboard: service.clipboard))
    defer {
      model.close()
      service.stop()
      defaults.removePersistentDomain(forName: name)
    }
    for i in 0..<230 { try await store.record(.text("row-\(i)")) }
    await model.load()
    model.step(100)
    model.confirm()
    let stale = model.searchTask
    model.query = "row-19"
    await stale?.value
    await model.searchTask?.value
    XCTAssertEqual(board.writes, 0)
    XCTAssertEqual(model.current?.title, "row-199")
    model.query = ""
    await model.searchTask?.value
    model.step(100)
    model.confirm()
    board.external("changed")
    await model.searchTask?.value
    XCTAssertEqual(board.writes, 0)
    XCTAssertEqual(board.text, "changed")
    XCTAssertEqual(model.error, ClipboardError.changed.localizedDescription)
    model.extendPage()
    let pending = try XCTUnwrap(model.searchTask)
    model.close()
    await pending.value
    XCTAssertTrue(model.rows.isEmpty)
    XCTAssertTrue(model.results.isEmpty)
    XCTAssertFalse(model.hasMore)
    XCTAssertEqual(board.writes, 0)
  }

  func testLoadingSkipsAnEntirePageOfRemovedItems() async throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    let store = HistoryStore(url: database())
    let service = HistoryService(
      defaults: defaults, clipboard: Clipboard(TestBoard()), store: store)
    let model = HistoryModel(history: service, pins: PinBoard(clipboard: service.clipboard))
    defer {
      model.close()
      service.stop()
      defaults.removePersistentDomain(forName: name)
    }
    for i in 0..<212 { try await store.record(.text("page-\(i)")) }
    await model.load()
    let rows = try await store.list()
    for row in rows[100..<200] { _ = try await store.remove(row) }
    model.extendPage()
    await model.searchTask?.value
    XCTAssertFalse(model.hasMore)
    XCTAssertEqual(model.rows.map(\.id), Array(rows.prefix(100) + rows.suffix(12)).map(\.id))
  }

  func testBurstOfObservedCopiesDrainsInOrderAndDoesNotReinsertOwnWrites() async throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    let board = TestBoard()
    let store = HistoryStore(url: database(), maxCount: 1000)
    let service = HistoryService(defaults: defaults, clipboard: Clipboard(board), store: store)
    defer {
      service.stop()
      defaults.removePersistentDomain(forName: name)
    }
    service.policy = HistoryPolicy(copies: true, external: true, rapid: true)
    var errors = [String]()
    service.onFailure = { errors.append($0) }
    for i in 0..<1000 {
      board.external("copy-\(i)")
      service.checkForChange()
      if i % 100 == 0 { await Task.yield() }
    }
    await service.flush()
    let rows = try await store.list()
    XCTAssertEqual(rows.map(\.title), (0..<1000).reversed().map { "copy-\($0)" })
    XCTAssertFalse(service.hasPendingWrites)
    XCTAssertTrue(errors.isEmpty)
    XCTAssertEqual(board.writes, 0)
    try service.clipboard.copy(.text("own"), record: false)
    service.checkForChange()
    await service.flush()
    let after = try await store.list()
    XCTAssertEqual(after.map(\.id), rows.map(\.id))
  }

  func testDiskUsageRefreshesAndRollbackTruncatesSpilledWAL() async throws {
    let file = database()
    let limit = 4 * 1024 * 1024
    let db = HistoryStore(url: file, maxBytes: limit, days: 0)
    try await db.record(.text(String(repeating: "a", count: 900000)))
    let data = try await db.list()
    try await db.star(XCTUnwrap(data.first))
    let before = try await db.usage()
    try await db.record(.text(String(repeating: "b", count: 800000)))
    let next = try await db.usage()
    XCTAssertGreaterThan(next.database, before.database)
    let bytes = try FileManager.default.attributesOfItem(atPath: file.path)
    XCTAssertEqual(next.database, (bytes[.size] as? NSNumber)?.intValue)
    do {
      try await db.record(.text(String(repeating: "c", count: 3_500_000)))
      XCTFail("Pinned entry leaves insufficient space")
    } catch HistoryError.capacity {}
    let after = try await db.usage()
    XCTAssertLessThanOrEqual(after.total, limit)
    let saved = try await db.list()
    XCTAssertEqual(saved.count, 2)
    XCTAssertTrue(saved.last?.star == true)
  }

  func testReindexVersionTwoKeepsFullTextStarsAndCorrectsSplitPrefixes() async throws {
    let file = database()
    let text =
      String(repeating: "x", count: 508) + "cafe\u{301}验收" + String(repeating: "文", count: 75000)
    let first = HistoryStore(url: file)
    try await first.record(.text(text))
    let rows = try await first.list()
    try await first.star(XCTUnwrap(rows.first))
    var handle: OpaquePointer?
    XCTAssertEqual(sqlite3_open(file.path, &handle), SQLITE_OK)
    let sql = """
      DROP TRIGGER remove_short;
      DROP TABLE short_search;
      DROP TABLE image_sizes;
      DROP INDEX by_directory;
      DROP TABLE body_offsets;
      UPDATE clips SET preview=substr(preview,1,511)||'e';
      PRAGMA user_version=2;
      """
    XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
    sqlite3_close(handle)
    let reopened = HistoryStore(url: file)
    let snapshot = try await reopened.snapshot()
    let row = try XCTUnwrap(snapshot.rows.first)
    XCTAssertTrue(row.star)
    XCTAssertEqual(row.id, rows[0].id)
    let saved = try await reopened.clip(row.id)
    XCTAssertEqual(saved.data, Data(text.utf8))
    let hits = try await reopened.pagedSearch("验收", in: snapshot.keys) { _, _ in }
    XCTAssertEqual(hits[row.id]?.rank, .literal)
    let falsePositive = try await reopened.search("cafe", in: snapshot.rows)
    XCTAssertTrue(falsePositive.isEmpty)
  }
}
