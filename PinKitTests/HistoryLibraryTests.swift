import AppKit
import SQLite3
import XCTest

@testable import PinKit

@MainActor final class HistoryLibraryTests: XCTestCase {
  private func folder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    return root
  }

  func testPrefixAndDeepSearchPreserveTextAndOffsets() async throws {
    let store = HistoryStore(url: try folder().appending(path: "library.sqlite"))
    for prefix in [String(repeating: "a", count: 70000), String(repeating: "👩‍💻中文", count: 25000)] {
      let value =
        String(repeating: "x", count: 600) + " FTS \"query\" " + prefix + " Key\0Tail Z_E_D"
      try await store.record(.text(value))
      let rows = try await store.list()
      let row = try XCTUnwrap(rows.first)
      XCTAssertEqual(row.preview.utf8.count, 512)
      let indexed = try await store.indexText(row.id)
      XCTAssertEqual(indexed.unicodeScalars.count, 65536)
      let fast = try await store.indexedHits("fts \"query\"")
      XCTAssertEqual(fast[row.id]?.rank, .literal)
      for (query, kind) in [("key\0tail", HistoryMatch.Rank.literal), ("ZED", .subsequence)] {
        let hits = try await store.search(query, in: rows)
        let match = try XCTUnwrap(hits[row.id])
        XCTAssertEqual(match.rank, kind)
        let page = try await store.preview(row, offset: nil, matches: match.ranges)
        XCTAssertEqual(
          page.ranges.map { (page.text as NSString).substring(with: $0) }.joined().lowercased(),
          query.lowercased())
        XCTAssertLessThanOrEqual(page.text.utf16.count, HistoryPage.length + 10)
      }
      let restored = try await store.clip(row.id)
      XCTAssertEqual(restored.text, value)
      let removed = try await store.remove(row)
      let gone = try await store.indexedHits("query")
      XCTAssertNil(gone[row.id])
      try await store.restore(removed)
    }
  }

  func testPreviewsSurviveReopenWithoutOriginalAndDeletionCleansUp() async throws {
    let db = try folder().appending(path: "library.sqlite")
    let store = HistoryStore(url: db)
    let picture = try sampleClip(width: 1200)
    try await store.record(picture)
    let rows = try await store.list()
    let row = try XCTUnwrap(rows.first)
    let root = HistoryAssets(database: db).root
    let dir = try XCTUnwrap(
      FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
    let original = dir.appending(path: "original")
    try FileManager.default.removeItem(at: original)
    let reader = HistoryStore(url: db)
    for size in [100, 620] {
      let image = try await reader.thumbnail(row.id, size: size)
      XCTAssertEqual(image.width, size)
    }
    try picture.data.write(to: original)
    let removed = try await reader.remove(row)
    XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    try await reader.restore(removed)
    let restored = try await reader.clip(row.id)
    XCTAssertEqual(restored.data, picture.data)
    try await reader.clear()
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
  }

  func testRollbackLeavesOriginalAssetsAndIndex() async throws {
    let url = try folder().appending(path: "library.sqlite")
    let store = HistoryStore(url: url, maxCount: 1)
    let original = try sampleClip()
    try await store.record(original)
    let rows = try await store.list()
    let row = try XCTUnwrap(rows.first)
    try await store.indexCapture(row.id, text: "old invoice")
    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
    defer { sqlite3_close(db) }
    XCTAssertEqual(
      sqlite3_exec(
        db, "CREATE TRIGGER reject BEFORE INSERT ON clips BEGIN SELECT RAISE(ABORT,'reject'); END",
        nil, nil, nil), SQLITE_OK)
    do {
      try await store.record(sampleClip(width: 900))
      XCTFail("Expected rollback")
    } catch HistoryError.database {}
    let kept = try await store.clip(row.id)
    XCTAssertEqual(kept.data, original.data)
    XCTAssertEqual(kept.recognized, "old invoice")
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: HistoryAssets(database: url).root.path)
        .count, 1)
  }

  func testFilesRequireOptInAndEveryItemMustPassPrivacyChecks() async throws {
    let board = TestBoard()
    let clipboard = Clipboard(board)
    let folder = try folder()
    let urls = ["合 同.pdf", "notes.txt"].map { folder.appending(path: $0) }
    for url in urls { try Data("sample".utf8).write(to: url) }
    board.items = urls.map { url in
      let item = NSPasteboardItem()
      item.setString(url.absoluteString, forType: .fileURL)
      item.setString("com.apple.finder", forType: .init("org.nspasteboard.source"))
      return item
    }
    XCTAssertNil(try clipboard.snapshot(manualPin: false))
    clipboard.recordFiles = true
    clipboard.exclusions = ["com.apple.finder"]
    XCTAssertNil(try clipboard.snapshot(manualPin: false))
    clipboard.exclusions = []
    guard case .ready(let clip) = try clipboard.snapshot(manualPin: false) else {
      return XCTFail("No files")
    }
    XCTAssertEqual(clip.source, "com.apple.finder")
    XCTAssertEqual(clip.fileURLs, urls)
    board.items[1].setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
    XCTAssertNil(try clipboard.snapshot(manualPin: false))
    try clipboard.copy(clip)
    XCTAssertEqual(
      board.items.compactMap { $0.string(forType: .fileURL) }, urls.map(\.absoluteString))
    board.external("keep")
    try FileManager.default.removeItem(at: urls[1])
    XCTAssertThrowsError(try clipboard.copy(clip))
    XCTAssertEqual(board.text, "keep")
  }

  func testExpirationAndReducedLimitsKeepFavorites() async throws {
    let url = try folder().appending(path: "library.sqlite")
    let db = HistoryStore(url: url)
    try await db.record(.text("favorite"))
    let before = try await db.list()
    try await db.star(XCTUnwrap(before.first))
    try await db.record(.text("old"))
    var sql: OpaquePointer?
    XCTAssertEqual(sqlite3_open(url.path, &sql), SQLITE_OK)
    defer { sqlite3_close(sql) }
    XCTAssertEqual(sqlite3_exec(sql, "UPDATE clips SET updated=1", nil, nil, nil), SQLITE_OK)
    let remaining = try await db.list()
    XCTAssertEqual(remaining.map(\.title), ["favorite"])
    for i in 0...101 { try await db.record(.text("recent \(i)")) }
    try await db.configure(HistoryLimits(count: 100, mebibytes: 200, days: 0))
    let saved = try await db.list()
    XCTAssertEqual(saved.count, 100)
    XCTAssertEqual(saved.last?.title, "favorite")
    XCTAssertEqual(saved.first?.title, "recent 101")
  }

  func testSourceFilterAndPagedKeyboardSelection() async throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    let board = TestBoard()
    let service = HistoryService(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    let model = HistoryModel(history: service, pins: PinBoard(clipboard: service.clipboard))
    defer {
      model.close()
      service.stop()
      defaults.removePersistentDomain(forName: name)
    }
    for i in 0...105 {
      var text = Clip.text("row \(i)")
      text.source = i == 1 ? "org.example" : "org.other"
      try await service.store.record(text)
    }
    await model.load()
    XCTAssertEqual(model.pageSize, 100)
    XCTAssertEqual(model.rows.count, 100)
    model.step(101)
    await model.searchTask?.value
    XCTAssertEqual(model.current?.title, "row 4")
    XCTAssertGreaterThan(model.pageSize, 100)
    model.source = "org.example"
    await model.searchTask?.value
    XCTAssertEqual(model.results.map(\.title), ["row 1"])
    XCTAssertEqual(HistoryFormat.classify("#abc"), .color)
    XCTAssertEqual(HistoryFormat.classify("https://example.org"), .link)
    XCTAssertEqual(HistoryFormat.classify("[]"), .json)
    XCTAssertEqual(HistoryFormat.classify("func f() {}"), .code)
    try await service.setLimits(.init(count: 500, mebibytes: 1024, days: 7))
    XCTAssertEqual(HistoryPolicy.loadLimits(defaults), service.limits)
  }

  func testOptInOCRIndexesOnlyEligibleCapturesWithoutClipboardWrites() async throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    let board = TestBoard()
    let service = HistoryService(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    defer {
      service.stop()
      defaults.removePersistentDomain(forName: name)
    }
    service.policy.captures = true
    var shot = Clip(kind: .capture, data: try Renderer.encodePNG(ToolTests.recognitionCard()))
    shot.indexableCapture = true
    service.record(shot)
    await service.flush()
    let initial = try await service.store.list()
    XCTAssertEqual(initial.first?.preview, "")
    service.policy.screenshotSearch = true
    shot.indexableCapture = false
    service.record(shot)
    await service.flush()
    let skipped = try await service.store.list()
    XCTAssertEqual(skipped.first?.preview, "")
    shot.indexableCapture = true
    service.record(shot)
    await service.flush()
    let limit = ContinuousClock.now + .seconds(12)
    while ContinuousClock.now < limit {
      let rows = try await service.store.list()
      let hits = try await service.store.search("2026", in: rows)
      if hits.values.first?.rank == .literal {
        XCTAssertEqual(board.writes, 0)
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTFail(service.issue ?? "Recognition did not finish")
  }
}
