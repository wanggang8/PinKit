import AppKit
import SQLite3
import XCTest

@testable import PinKit

@MainActor final class HistoryPersistenceTests: XCTestCase {
  private func withDatabase(_ run: @MainActor (HistoryModel, URL, TestBoard) async throws -> Void)
    async throws
  {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("history.sqlite")
    let board = TestBoard()
    let service = HistoryService(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: path))
    let model = HistoryModel(history: service, pins: PinBoard(clipboard: service.clipboard))
    defer {
      for pin in model.pins.windows { pin.close() }
      model.close()
      service.stop()
      defaults.removePersistentDomain(forName: id)
    }
    try await run(model, path, board)
  }

  func testUndoKeepsVisibleOrderDuringBackgroundCopies() async throws {
    try await withDatabase { model, path, board in
      let db = model.history.store
      for value in ["first", "middle", "last"] { try await db.record(.text(value)) }
      await model.load()
      let original = model.rows
      let target = original[1]
      await model.act(.star, on: target)
      model.selected = original[2].id
      await model.act(.remove, on: model.rows[1])
      XCTAssertEqual(model.results.map(\.title), ["last", "first"])
      XCTAssertEqual(model.selected, original[2].id)
      XCTAssertEqual(board.writes, 0)
      try await db.record(.text("background"))
      model.filter = .stars
      await model.undo()
      XCTAssertEqual(model.results.map(\.id), [target.id])
      model.filter = .all
      XCTAssertEqual(model.results.map(\.id), original.map(\.id))
      model.close()
      XCTAssertNil(model.undoItem)
      let reopened = try await HistoryStore(url: path).list()
      XCTAssertEqual(reopened.map(\.title), ["background", "last", "middle", "first"])
      XCTAssertTrue(reopened[2].star)
    }
  }

  func testUndoUsesDatabaseMetadataAtDeletion() async throws {
    try await withDatabase { model, path, _ in
      let db = model.history.store
      try await db.record(.text("recent"))
      try await db.record(.text("other"))
      await model.load()
      let snapshot = try XCTUnwrap(model.rows.last)
      try await db.record(.text("recent"))
      let updated = try await db.list()
      XCTAssertEqual(updated.first?.id, snapshot.id)
      await model.act(.remove, on: snapshot)
      await model.undo()
      let reopened = try await HistoryStore(url: path).list()
      XCTAssertEqual(reopened.map(\.id), updated.map(\.id))
      XCTAssertEqual(reopened.first?.updated, updated.first?.updated)
    }
  }

  func testAllStarredAndTooLargeFailuresKeepOriginalRows() async throws {
    let db = HistoryStore(url: nil, maxCount: 2, maxBytes: 8)
    for text in ["aaa", "bbb"] { try await db.record(.text(text)) }
    let items = try await db.list()
    for row in items { try await db.star(row) }
    for text in ["c", "0123456789"] {
      do {
        try await db.record(.text(text))
        XCTFail("should be over capacity")
      } catch HistoryError.capacity {}
      let kept = try await db.list()
      XCTAssertEqual(kept.map(\.id), items.map(\.id))
      XCTAssertTrue(kept.allSatisfy(\.star))
    }
  }

  func testInsertFailureRollsBackEvictionAndReleasesTransaction() async throws {
    try await withDatabase { _, path, _ in
      let store = HistoryStore(url: path, maxCount: 1)
      try await store.record(.text("keep"))
      let before = try await store.list()
      var handle: OpaquePointer?
      XCTAssertEqual(sqlite3_open(path.path, &handle), SQLITE_OK)
      defer { sqlite3_close(handle) }
      let reject = """
        CREATE TRIGGER reject_insert BEFORE INSERT ON clips
        BEGIN SELECT RAISE(ABORT, 'insert rejected'); END
        """
      XCTAssertEqual(sqlite3_exec(handle, reject, nil, nil, nil), SQLITE_OK)
      do {
        try await store.record(.text("replacement"))
        XCTFail("The insert should fail after evicting the oldest row")
      } catch HistoryError.database(let code) {
        XCTAssertEqual(code, SQLITE_CONSTRAINT)
      }
      let restored = try await HistoryStore(url: path).list()
      XCTAssertEqual(restored.map(\.id), before.map(\.id))
      XCTAssertEqual(sqlite3_exec(handle, "DROP TRIGGER reject_insert", nil, nil, nil), SQLITE_OK)
      try await store.record(.text("replacement"))
      let rows = try await store.list()
      XCTAssertEqual(rows.map(\.title), ["replacement"])
    }
  }

  func testFailedInitializationRollsBackAndLockedDatabaseReportsFailure() async throws {
    try await withDatabase { model, path, _ in
      try FileManager.default.createDirectory(
        at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
      var db: OpaquePointer?
      XCTAssertEqual(sqlite3_open(path.path, &db), SQLITE_OK)
      defer { sqlite3_close(db) }
      func sql(_ statement: String) throws {
        _ = try XCTUnwrap(db)
        XCTAssertEqual(sqlite3_exec(db, statement, nil, nil, nil), SQLITE_OK, statement)
      }
      try sql(
        "CREATE TABLE old(data TEXT); INSERT INTO old VALUES('kept'); CREATE INDEX by_content ON old(data);"
      )
      let store = model.history.store
      do {
        try await store.record(.text("do not insert"))
        XCTFail("initialization should fail")
      } catch HistoryError.database {}
      var check: OpaquePointer?
      XCTAssertEqual(
        sqlite3_prepare_v2(
          db,
          "SELECT data, (SELECT count(*) FROM sqlite_master WHERE name='clips'), (SELECT user_version FROM pragma_user_version) FROM old",
          -1, &check, nil), SQLITE_OK)
      XCTAssertEqual(sqlite3_step(check), SQLITE_ROW)
      XCTAssertEqual(String(cString: sqlite3_column_text(check, 0)), "kept")
      XCTAssertEqual(sqlite3_column_int(check, 1), 0)
      XCTAssertEqual(sqlite3_column_int(check, 2), 0)
      sqlite3_finalize(check)
      try sql("DROP INDEX by_content")
      try await store.record(.text("original"))
      try sql("BEGIN IMMEDIATE")
      model.history.policy.copies = true
      model.history.record(.text("blocked"))
      await model.history.flush()
      XCTAssertTrue(model.history.issue?.contains("SQLite") == true)
      try sql("ROLLBACK")
      let kept = try await HistoryStore(url: path).list()
      XCTAssertEqual(kept.map(\.title), ["original"])
    }
  }
}

extension HistoryPersistenceTests {
  func testAllImageRoutesAndCrossFilterUndoSurviveReopen() async throws {
    try await withDatabase { model, path, board in
      let service = model.history
      let db = service.store
      service.policy = HistoryPolicy(captures: true, copies: true)
      board.external("sentinel")
      let capture = try sampleClip(width: 600)
      let file = path.deletingLastPathComponent().appendingPathComponent("capture.png")
      try await ImageOutput.write(capture.data, to: file)
      service.record(capture)
      await service.flush()
      let saved = try await db.list()
      let first = try XCTUnwrap(saved.first)
      try await db.star(first)
      try model.pins.pin(capture)
      service.record(capture)
      await service.flush()
      XCTAssertEqual(board.text, "sentinel")
      let pin = try XCTUnwrap(model.pins.windows.first)
      pin.copyPin()
      await service.flush()
      let image = Clip(kind: .image, data: try Data(contentsOf: file))
      try service.clipboard.copy(image)
      await service.flush()
      let other = try sampleClip(kind: .image, width: 620)
      try service.clipboard.copy(other)
      let source = try testFrame(width: 600, height: 400)
      var selection = try XCTUnwrap(Selection(source.display.bounds))
      selection.add(
        Annotation(
          tool: .rectangle, ink: .white, width: 4,
          points: [.init(x: 90, y: 90), .init(x: 340, y: 250)]))
      let marked = Clip(kind: .capture, data: try Renderer.png(source.image, selection: selection))
      try service.clipboard.copy(marked)
      await service.flush()
      let change = board.changeCount
      await model.load()
      XCTAssertEqual(model.rows.count, 3)
      model.filter = .captures
      XCTAssertEqual(model.results.count, 2)
      XCTAssertTrue(model.results.allSatisfy { $0.width == 600 && $0.height == 400 })
      let original = try XCTUnwrap(model.results.first { $0.id == first.id })
      XCTAssertTrue(original.star)
      let stored = try await db.clip(original.id)
      XCTAssertEqual(
        stored.created.timeIntervalSince1970, capture.created.timeIntervalSince1970,
        accuracy: 0.00001)
      model.filter = .images
      XCTAssertEqual(model.results.count, 3)
      let order = model.results.map(\.updated)
      await model.act(.pin, on: original)
      let pinned = try await db.list()
      XCTAssertEqual(pinned.map(\.updated), order)
      XCTAssertEqual(board.changeCount, change)
      model.filter = .stars
      await model.act(.remove, on: model.current)
      model.filter = .captures
      XCTAssertEqual(model.results.count, 1)
      await model.undo()
      XCTAssertEqual(model.results.count, 2)
      model.filter = .stars
      XCTAssertEqual(model.results.map(\.id), [first.id])
      model.close()
      let reopened = try await HistoryStore(url: path).list()
      XCTAssertEqual(reopened.map(\.id), pinned.map(\.id))
      XCTAssertEqual(reopened.filter(\.star).map(\.id), [first.id])
    }
  }

  func testFailedCopyAndVanishedTargetNeverCopyAnotherRow() async throws {
    try await withDatabase { model, _, board in
      let db = model.history.store
      for value in ["neighbor", "target"] { try await db.record(.text(value)) }
      await model.load()
      let target = try XCTUnwrap(model.current)
      var closed = false
      model.dismiss = { closed = true }
      board.rejectWrites = true
      await model.act(.copy, on: target)
      XCTAssertFalse(closed)
      XCTAssertNotNil(model.error)
      XCTAssertEqual(model.selected, target.id)
      board.rejectWrites = false
      _ = try await db.remove(target)
      await model.act(.copy, on: target)
      XCTAssertEqual(model.error, HistoryError.missing.localizedDescription)
      XCTAssertFalse(model.results.contains { $0.id == target.id })
      XCTAssertNil(model.current)
      XCTAssertFalse(closed)
      XCTAssertEqual(board.writes, 1)
      XCTAssertNil(board.text)
    }
  }

  func testClearingDuringPolicyChangeKeepsIndependentCopies() async throws {
    try await withDatabase { model, path, board in
      let service = model.history
      service.policy = HistoryPolicy(captures: true, copies: true)
      let image = try sampleClip()
      let file = path.deletingLastPathComponent().appendingPathComponent("exported.png")
      try await ImageOutput.write(image.data, to: file)
      try model.pins.pin(image)
      service.record(image)
      await service.flush()
      try service.clipboard.copy(.text("keep"))
      await service.flush()
      await model.load()
      await model.act(.star, on: model.rows.last)
      await model.act(.remove, on: model.rows.first)
      XCTAssertNotNil(model.undoItem)
      model.query = "截图"
      service.record(.text("pending"))
      service.policy.paused = true
      await service.flush()
      service.policy.paused = false
      service.record(.text("excluded"))
      service.policy.excluded = "org.private"
      await service.flush()
      let kept = try await HistoryStore(url: path).list()
      XCTAssertEqual(kept.count, 1)
      XCTAssertTrue(kept.first?.star == true)
      service.onClear = { [weak model] in model?.close() }
      service.record(.text("queued"))
      await service.clear()
      await service.flush()
      let rows = try await HistoryStore(url: path).list()
      XCTAssertTrue(rows.isEmpty)
      XCTAssertNil(model.undoItem)
      XCTAssertTrue(model.query.isEmpty)
      XCTAssertTrue(model.rows.isEmpty)
      XCTAssertEqual(model.pins.windows.first?.clip.data, image.data)
      XCTAssertEqual(board.text, "keep")
      XCTAssertEqual(try Data(contentsOf: file), image.data)
    }
  }
}

extension HistoryPersistenceTests {
  func testUndoOrderAfterAnEarlierRowDisappears() async throws {
    try await withDatabase { model, _, _ in
      let store = model.history.store
      for text in ["last", "restore me", "stale", "first"] {
        try await store.record(.text(text))
      }
      await model.load()
      let stale = model.rows[1]
      await model.act(.remove, on: model.rows[2])
      _ = try await store.remove(stale)
      await model.act(.copy, on: stale)
      await model.undo()
      XCTAssertEqual(model.rows.map(\.title), ["first", "restore me", "last"])
    }
  }
}

extension HistoryPersistenceTests {
  func testFreshHistoryDirectoryIsPrivateAndCreatedOnDemand() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("History")
    let url = folder.appendingPathComponent("history.sqlite")
    let store = HistoryStore(url: url)
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    try await store.record(.text("test"))
    let attrs = try FileManager.default.attributesOfItem(atPath: folder.path)
    XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o700)
    let rows = try await HistoryStore(url: url).list()
    XCTAssertEqual(rows.map(\.title), ["test"])
  }
}
