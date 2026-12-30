import AppKit
import SQLite3
import XCTest

@testable import PinKit

@MainActor final class HistoryTextTests: XCTestCase {
  private func library() -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    addTeardownBlock { try FileManager.default.removeItem(at: folder) }
    return folder.appending(path: "notes.sqlite")
  }

  func testSparsePreviewAndUnicodePageBoundariesAfterReopen() async throws {
    let url = library()
    let text = String(repeating: "词e\u{301}🇨🇳👩🏽‍💻\r\n🧭abc", count: 20000) + "页尾"
    try await HistoryStore(url: url).record(.text(text))
    let store = HistoryStore(url: url)
    let rows = try await store.list()
    let row = try XCTUnwrap(rows.first)
    let last = row.textLength - 2
    let position = try await store.textPosition(row, near: last)
    XCTAssertGreaterThan(position.bytes, HistoryText.blockSize)
    let tail = try await store.preview(
      row, offset: nil, matches: [NSRange(location: last, length: 2)])
    XCTAssertEqual((tail.text as NSString).substring(with: try XCTUnwrap(tail.ranges.first)), "页尾")
    var offset = 0
    var rebuilt = ""
    while offset < row.textLength {
      let page = try await store.preview(row, offset: offset, matches: [])
      XCTAssertEqual(page.bounds.location, offset)
      XCTAssertTrue(page.bounds.length > 0)
      guard NSMaxRange(page.bounds) > offset else { break }
      rebuilt += page.text
      offset = NSMaxRange(page.bounds)
    }
    XCTAssertEqual(Data(rebuilt.utf8), Data(text.utf8))
    let removed = try await store.remove(row)
    try await store.restore(removed)
    let restored = try await store.clip(row.id)
    XCTAssertEqual(restored.data, Data(text.utf8))
    let restoredPosition = try await store.textPosition(row, near: last)
    XCTAssertEqual(restoredPosition.bytes, position.bytes)
  }

  func testLiteralAcrossBlocksWinsOverEarlierFuzzyHit() async throws {
    let store = HistoryStore(url: library())
    let long = String(repeating: "x", count: HistoryText.blockSize)
    for token in ["CrossBoundary", "A\0Bc", "🧭跨块搜索", "a\u{301}bc", "周五👩🏽‍💻"] {
      let fuzzy = token.map(String.init).joined(separator: "-")
      let prefix =
        fuzzy + String(repeating: "x", count: HistoryText.blockSize - fuzzy.utf8.count - 2)
      let value = prefix + token + long
      try await store.record(.text(value))
      let rows = try await store.list()
      let row = try XCTUnwrap(rows.first)
      let result = try await store.search(token, in: [row])
      let hit = try XCTUnwrap(result[row.id])
      XCTAssertEqual(hit.rank, .literal)
      XCTAssertEqual(hit.ranges, [NSRange(location: prefix.utf16.count, length: token.utf16.count)])
      let page = try await store.preview(row, offset: nil, matches: hit.ranges)
      XCTAssertEqual(
        (page.text as NSString).substring(with: try XCTUnwrap(page.ranges.first)), token)
    }
  }

  func testSubsequenceCarriesOffsetsBetweenMixedAndASCIIBlocks() async throws {
    let store = HistoryStore(url: library())
    let gap = String(repeating: "x", count: HistoryText.blockSize + 15)
    let text = gap + "Z中" + gap + "E" + gap + "D"
    try await store.record(.text(text))
    let rows = try await store.list()
    let row = try XCTUnwrap(rows.first)
    for query in ["zed", "z中ed", " Zed! ", "mismatch"] {
      let match = try await store.search(query, in: rows)[row.id]
      let expected = HistoryMatch.find(query, row: row, text: text)
      XCTAssertEqual(match?.rank, expected?.rank)
      XCTAssertEqual(match?.ranges, expected?.ranges)
    }
  }

  func testShortChineseQueryProducesEarlyHitAndFindsTheUnindexedTail() async throws {
    let store = HistoryStore(url: library())
    let gap = String(repeating: "a", count: HistoryText.blockSize)
    try await store.record(.text(String(repeating: "a", count: 1200) + "需求" + gap))
    try await store.record(.text(gap + "需求"))
    let rows = try await store.list()
    var partial = [Set<String>]()
    let matches = try await store.search("需求", in: rows) { partial.append(Set($0.keys)) }
    XCTAssertEqual(partial.first, Set([rows[1].id]))
    XCTAssertEqual(Set(matches.keys), Set(rows.map(\.id)))
  }

  func testCancelledQueryDoesNotPublishMoreOrInterruptAWrite() async throws {
    let store = HistoryStore(url: library())
    try await store.record(.text("target"))
    try await store.record(.text(String(repeating: "x", count: HistoryText.blockSize * 3)))
    let rows = try await store.list()
    let job = Task {
      try await store.search("target", in: rows) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      _ = try await job.value
      XCTFail("A cancelled search must not return final results")
    } catch is CancellationError {}
    try await store.record(.text("kept"))
    let updated = try await store.list()
    XCTAssertEqual(updated.first?.preview, "kept")
  }

  func testHistoryWithoutCheckpointsStillSupportsDeepPreview() async throws {
    let url = library()
    let value = String(repeating: "中文🌿", count: 60000) + "tail"
    try await HistoryStore(url: url).record(.text(value))
    var handle: OpaquePointer?
    XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
    XCTAssertEqual(sqlite3_exec(handle, "DROP TABLE body_offsets", nil, nil, nil), SQLITE_OK)
    sqlite3_close(handle)
    let reader = HistoryStore(url: url)
    let rows = try await reader.list()
    let row = try XCTUnwrap(rows.first)
    let page = try await reader.preview(row, offset: row.textLength - 4, matches: [])
    XCTAssertEqual(page.text, "tail")
  }

  func testPasswordManagersAreExcludedWithoutUserRules() {
    for bundle in [
      "com.apple.Passwords", "com.apple.Passwords.MenuBarExtra", "com.1password.1password",
      "com.bitwarden.desktop", "org.keepassxc.keepassxc",
    ] {
      let item = NSPasteboardItem()
      item.setString("sample", forType: .string)
      XCTAssertFalse(Clipboard.allowed(item, excluding: [], frontmost: bundle))
      item.setString(bundle, forType: .init("org.nspasteboard.source"))
      XCTAssertFalse(Clipboard.allowed(item, excluding: []))
      XCTAssertFalse(Clipboard.allowed(item, excluding: [], file: true))
    }
    let ordinary = NSPasteboardItem()
    ordinary.setString("com.example.Notes", forType: .init("org.nspasteboard.source"))
    XCTAssertTrue(Clipboard.allowed(ordinary, excluding: []))
    XCTAssertFalse(Clipboard.allowed(ordinary, excluding: ["com.example.notes"]))
  }
}

extension HistoryTextTests {
  func testConcurrentSearchSnapshotDoesNotBlockWritesOrReuseDeletedIDs() async throws {
    let url = library()
    let store = HistoryStore(url: url)
    let text = String(repeating: "中🙂abc", count: 50000) + "TAIL"
    try await store.record(.text(text))
    let rows = try await store.list()
    let row = try XCTUnwrap(rows.first)
    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
    defer { sqlite3_close(db) }
    XCTAssertEqual(sqlite3_exec(db, "BEGIN; SELECT id FROM clips", nil, nil, nil), SQLITE_OK)
    async let hit = store.search("TAIL", in: rows)
    try await store.record(.text("concurrent write"))
    let matches = try await hit
    XCTAssertEqual(matches[row.id]?.rank, .literal)
    _ = try await store.remove(row)
    XCTAssertEqual(sqlite3_exec(db, "COMMIT", nil, nil, nil), SQLITE_OK)
    try await store.record(.text(text + "new"))
    let stale = try await store.search("TAIL", in: [row])
    XCTAssertTrue(stale.isEmpty)
    let current = try await store.list()
    XCTAssertEqual(current.count, 2)
    let currentMatches = try await store.search("TAIL", in: current)
    XCTAssertEqual(currentMatches.count, 1)
  }

  func testBlockSearchMatchesFoundationAcrossEverySplit() {
    let examples = [
      ("a---B---c→ABC", "abc"), ("e\u{301}   a🇨🇳👩🏽‍💻b", "É"), ("a\0b🔎", "A\0B"),
      ("Hello Straße / 中文", "STRASSE"), ("abc\r\ndef", "c\r\nd"), ("🔎 A---B___c", "abc"),
      ("中文e\u{301} 🧭start", "é 🧭s"), ("This [a].* is literal", "[a].*"),
      ("123_abc🔗987", "A7"), ("a K e\r\nY", "key"),
    ]
    for (text, query) in examples {
      let source = text as NSString
      let literal = source.range(of: query, options: .caseInsensitive)
      for split in text.indices.dropFirst() {
        var scanner = HistoryTextScanner(query)
        let match =
          scanner.scan(String(text[..<split])) ?? scanner.scan(String(text[split...]))
          ?? scanner.fuzzyMatch
        if literal.location == NSNotFound {
          XCTAssertEqual(match?.rank, .subsequence, query)
          XCTAssertEqual(
            match?.ranges.map { source.substring(with: $0) }.joined().lowercased(),
            query.lowercased(), query)
        } else {
          XCTAssertEqual(match?.rank, .literal, query)
          XCTAssertEqual(match?.ranges, [literal], query)
        }
      }
    }
  }
}

extension HistoryTextTests {
  func testFirstDeepLiteralIsAvailableBeforeFinalResults() async throws {
    let store = HistoryStore(url: library())
    let prefix = String(repeating: "x", count: HistoryText.blockSize + 10)
    try await store.record(.text(prefix + "second-request"))
    try await store.record(.text(prefix + "first-request"))
    let rows = try await store.list()
    var partial = [[String: HistoryMatch]]()
    let final = try await store.search("request", in: rows) { partial.append($0) }
    XCTAssertEqual(partial.count, 1)
    XCTAssertEqual(partial.first?[rows[0].id]?.rank, .literal)
    XCTAssertEqual(final.count, 2)
  }
}

extension HistoryTextTests {
  func testComposedBoundariesRoundTripAndPreviousPageRestoresSameRange() async throws {
    let store = HistoryStore(url: library())
    for edge in ["👩🏽‍💻", "👨‍👩‍👧‍👦", "👩‍💻", "🛠️", "e\u{301}", "🇨🇳", "🙂", "\r\n", "abc"] {
      for length in [40000, 110000] {
        let text =
          String(repeating: "中", count: HistoryPage.length - 1) + edge
          + String(repeating: "文", count: length)
        try await store.record(.text(text))
        let rows = try await store.list()
        let row = try XCTUnwrap(rows.first)
        let board = TestBoard()
        try Clipboard(board).copy(try await store.clip(row.id))
        XCTAssertEqual(board.text.map { Data($0.utf8) }, Data(text.utf8))
        var rebuilt = Data()
        var offsets = [NSRange]()
        for i in 0..<20 {
          let page = try await store.preview(row, offset: nil, matches: [], pageIndex: i)
          XCTAssertEqual(page.bounds.location, offsets.last.map(NSMaxRange) ?? 0, edge)
          XCTAssertNotNil(Range(page.bounds, in: text), edge)
          rebuilt.append(contentsOf: page.text.utf8)
          offsets.append(page.bounds)
          if NSMaxRange(page.bounds) == row.textLength { break }
        }
        XCTAssertEqual(rebuilt, Data(text.utf8), edge)
        for i in offsets.indices.reversed() {
          let page = try await store.preview(row, offset: nil, matches: [], pageIndex: i)
          XCTAssertEqual(page.bounds, offsets[i])
        }
        try await store.clear()
      }
    }
  }

  func testNoFalseMatchesAtSummaryOrIndexCutoff() async throws {
    let store = HistoryStore(url: nil)
    for cut in [512, 65536] {
      for (edge, query) in [("e\u{301}", "cafe"), ("👩🏽‍💻", "caf👩")] {
        let value = String(repeating: "x", count: cut - 4) + "caf" + edge + "后续"
        try await store.record(.text(value))
        let rows = try await store.list()
        let row = try XCTUnwrap(rows.first)
        let actual = try await store.search(query, in: [row])
        XCTAssertNil(actual[row.id])
        let full = try await store.search("caf" + edge, in: [row])
        XCTAssertEqual(full[row.id]?.rank, .literal)
        let index = try await store.indexText(row.id)
        XCTAssertTrue(value.hasPrefix(index))
        XCTAssertTrue(value.hasPrefix(row.preview))
      }
    }
  }

  func testBoundaryExcerptIncludesNextBlock() async throws {
    let store = HistoryStore(url: library())
    for tail in ["Z-E-D", "ZED"] {
      let text = String(repeating: "x", count: HistoryText.blockSize - 2) + tail + "🧭跨块"
      try await store.record(.text(text))
      let rows = try await store.list()
      let result = try await store.search("zed", in: rows)
      XCTAssertEqual(result[rows[0].id]?.excerpt, tail + "🧭跨块")
    }
  }

  func testPagedSearchEqualsFullSearchWithShortHanAndMetadata() async throws {
    let store = HistoryStore(url: library())
    for i in 0..<257 {
      var text = Clip.text("行 \(i) " + (i % 9 == 0 ? "需求说明" : "其他") + (i % 11 == 0 ? "需-求" : ""))
      text.source = i % 23 == 0 ? "项目" : nil
      try await store.record(text)
    }
    try await store.record(.text(String(repeating: "🧭", count: 90000) + "需求说明"))
    let snap = try await store.snapshot()
    XCTAssertEqual(snap.rows.count, 100)
    XCTAssertEqual(snap.keys.count, 258)
    let all = try await store.list()
    for query in ["需", "需求", "需求说", "项目", "文本", "其他", "行 1", "🧭", "需-求", "未命中"] {
      let paged = try await store.pagedSearch(query, in: snap.keys) { _, _ in }
      let full = try await store.search(query, in: all)
      XCTAssertEqual(paged.mapValues(\.rank), full.mapValues(\.rank), query)
      XCTAssertEqual(paged.mapValues(\.ranges), full.mapValues(\.ranges), query)
    }
    let term = try XCTUnwrap(HanQuery("需求"))
    let exact = try await store.hanIDs(term, exact: true)
    let fuzzy = try await store.hanIDs(term, exact: false)
    XCTAssertGreaterThan(exact.count, 0)
    XCTAssertGreaterThan(fuzzy.count, exact.count)
    let first = try XCTUnwrap(all.first(where: { exact.contains($0.id) }))
    let deleted = try await store.remove(first)
    let after = try await store.hanIDs(term, exact: true)
    XCTAssertFalse(after.contains(first.id))
    try await store.restore(deleted)
    let restored = try await store.hanIDs(term, exact: true)
    XCTAssertEqual(restored, exact)
  }

  func testPageSelectionRefinementAndUndoDuringExternalRecopy() async throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    let board = TestBoard()
    let store = HistoryStore(url: library())
    let service = HistoryService(defaults: defaults, clipboard: Clipboard(board), store: store)
    let model = HistoryModel(history: service, pins: PinBoard(clipboard: service.clipboard))
    defer {
      model.close()
      service.stop()
      defaults.removePersistentDomain(forName: name)
    }
    for i in 0..<320 { try await store.record(.text("item-\(i)" + (i % 20 == 0 ? " 需求" : ""))) }
    await model.load()
    XCTAssertTrue(model.hasMore)
    XCTAssertEqual(model.rows.count, 100)
    let original = try await store.list()
    try await store.record(.text("item-3"))
    try await store.record(.text("extra"))
    model.step(226)
    await model.searchTask?.value
    XCTAssertEqual(model.current?.id, original[226].id)
    let target = try XCTUnwrap(model.current)
    await model.act(.star, on: target)
    await model.searchTask?.value
    XCTAssertTrue(model.current?.star == true)
    await model.act(.remove, on: model.current)
    await model.searchTask?.value
    await model.undo()
    await model.searchTask?.value
    XCTAssertEqual(model.current?.id, target.id)
    model.filter = .stars
    await model.searchTask?.value
    XCTAssertEqual(model.results.map(\.id), [target.id])
    model.filter = .all
    for q in ["需", "需求", "需求x", "item-3", "item-31", "item-", ""] {
      model.query = q
      await model.searchTask?.value
      while model.hasMore && model.error == nil {
        model.extendPage()
        await model.searchTask?.value
      }
      let expected = try await store.search(q, in: original)
      let ids =
        q.isEmpty
        ? original.map(\.id)
        : HistoryMatch.Rank.allCases.flatMap { r in
          original.compactMap { expected[$0.id]?.rank == r ? $0.id : nil }
        }
      XCTAssertEqual(model.results.map(\.id), ids, q)
    }
    XCTAssertEqual(board.writes, 0)
  }

  func testLargeWriteDeduplicationAndDiskBudget() async throws {
    let url = library()
    let budget = 4 * 1024 * 1024
    let store = HistoryStore(url: url, maxBytes: budget)
    let data = String(repeating: "a", count: 550000)
    let first = Clip.text(data + "1")
    let key = try await store.record(first)
    let saved = try await store.list()
    try await store.star(XCTUnwrap(saved.first))
    let repeatID = try await store.record(first)
    XCTAssertEqual(key, repeatID)
    for i in 2...18 { try await store.record(.text(data + String(i))) }
    let image = try sampleClip(width: 900)
    try await store.record(image)
    let usage = try await store.usage()
    XCTAssertGreaterThan(usage.media, image.data.count)
    XCTAssertLessThanOrEqual(usage.total, budget)
    let rows = try await store.list()
    XCTAssertLessThan(rows.count, 8)
    XCTAssertEqual(rows.last?.id, key)
    let restored = try await store.clip(XCTUnwrap(key))
    XCTAssertEqual(restored.data, first.data)
    do {
      try await store.record(.text(String(repeating: "x", count: budget - 1)))
      XCTFail("new item cannot fit beside favorites")
    } catch HistoryError.capacity {}
    let kept = try await store.list()
    XCTAssertEqual(kept.map(\.id), rows.map(\.id))
    let prior = try await store.clip(kept.first!.id)
    XCTAssertEqual(prior.data, image.data)
  }
}
