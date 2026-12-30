import AppKit
import XCTest

@testable import PinKit

@MainActor
final class HistorySearchTests: XCTestCase {
  private func withModel(_ work: (HistoryModel, TestBoard) async throws -> Void) async throws {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let board = TestBoard()
    let clipboard = Clipboard(board)
    let service = HistoryService(
      defaults: defaults, clipboard: clipboard, store: HistoryStore(url: nil))
    let model = HistoryModel(history: service, pins: PinBoard(clipboard: clipboard))
    defer {
      model.close()
      service.stop()
      defaults.removePersistentDomain(forName: id)
    }
    try await work(model, board)
  }

  func testFullTextMatchesRankBeforeSubsequencesAndCopyCompleteText() async throws {
    try await withModel { model, board in
      let prefix = String(repeating: "字", count: 5000) + "👩‍💻"
      let exact = prefix + "Secret"
      let fuzzy = prefix + "s_e_c_r_e_t"
      let db = model.history.store
      for value in [exact, "secret 2", fuzzy, "sret"] { try await db.record(.text(value)) }
      await model.load()
      model.query = "secret"
      await model.searchTask?.value
      XCTAssertEqual(
        model.results.map(\.id), [model.rows[2], model.rows[3], model.rows[1]].map(\.id))
      let row = try XCTUnwrap(model.results.last)
      let match = try XCTUnwrap(model.matches[row.id])
      XCTAssertTrue(match.excerpt.contains("s_e_c_r_e_t"))
      XCTAssertEqual(
        match.ranges.map { (fuzzy as NSString).substring(with: $0) }.joined(), "secret")
      await model.act(.copy, on: row)
      XCTAssertEqual(board.text, fuzzy)
      XCTAssertEqual(board.writes, 1)
    }
  }

  func testChangingQueryAndFilterCannotApplyStaleSearchOrAction() async throws {
    try await withModel { model, board in
      let db = model.history.store
      try await db.record(.text(String(repeating: "x", count: 5000) + "tail"))
      try await db.record(.text("second"))
      await model.load()
      let old = try XCTUnwrap(model.current)
      model.query = "tail"
      let stale = model.searchTask
      XCTAssertNil(model.current)
      model.query = "second"
      model.filter = .images
      await stale?.value
      XCTAssertTrue(model.results.isEmpty)
      for action in [HistoryModel.Action.copy, .remove] { await model.act(action, on: old) }
      XCTAssertEqual(board.writes, 0)
      let rows = try await db.list()
      XCTAssertEqual(rows.count, 2)
      model.filter = .all
      await model.searchTask?.value
      XCTAssertEqual(model.current?.id, old.id)
      model.query = "tail"
      let closed = model.searchTask
      model.close()
      await closed?.value
      XCTAssertTrue(model.results.isEmpty)
    }
  }

  func testCleanKeepsStarsAndExplicitClearRemovesEverything() async throws {
    try await withModel { model, board in
      let db = model.history.store
      try await db.record(.text("star"))
      let rows = try await db.list()
      try await db.star(XCTUnwrap(rows.first))
      try await db.record(.text("other"))
      await model.history.clear(keepingStars: true)
      let saved = try await db.list()
      XCTAssertEqual(saved.map(\.title), ["star"])
      XCTAssertEqual(saved.first?.star, true)
      await model.history.clear()
      let remaining = try await db.list()
      XCTAssertTrue(remaining.isEmpty)
      XCTAssertEqual(board.writes, 0)
    }
  }
}

extension HistorySearchTests {
  func testPreviewChangesOnlyExplicitlyAndClickCopiesItsOwnRow() async throws {
    try await withModel { model, board in
      for line in ["item 1", "item 2", "item 3"] {
        try await model.history.store.record(.text(line))
      }
      await model.load()
      let first = try XCTUnwrap(model.current)
      let last = try XCTUnwrap(model.results.last)
      model.preview(last.id)
      XCTAssertEqual(model.current?.id, last.id)
      model.step(-1)
      XCTAssertEqual(model.current?.title, "item 2")
      model.preview("missing id")
      XCTAssertEqual(model.current?.title, "item 2")
      XCTAssertEqual(board.writes, 0)
      var closes = 0
      model.dismiss = { closes += 1 }
      await model.act(.copy, on: first)
      XCTAssertEqual(board.text, first.title)
      XCTAssertEqual(board.writes, 1)
      XCTAssertEqual(closes, 1)
    }
  }

  private func preview(in window: HistoryWindow, matching text: String, scrolled: Bool = false)
    async throws -> NSTextView
  {
    @MainActor func field(in view: NSView) -> NSTextView? {
      if let value = view as? NSTextView, !value.isEditable, value.string == text { return value }
      return view.subviews.lazy.compactMap { field(in: $0) }.first
    }
    let root = try XCTUnwrap(window.contentView)
    for _ in 0..<60 {
      if let value = field(in: root), !scrolled || value.visibleRect.minY > 0 { return value }
      try await Task.sleep(for: .milliseconds(20))
    }
    return try XCTUnwrap(field(in: root))
  }

  func testTextViewScrollsToHighlightedMatchWhileKeepingEntireString() async throws {
    try await withModel { model, _ in
      let text = String(repeating: "Hello, 👋\n", count: 800) + "needle"
      try await model.history.store.record(.text(text))
      let window = HistoryWindow(history: model.history, pins: model.pins)
      defer { window.close() }
      await window.model.load()
      window.makeKeyAndOrderFront(nil)
      window.model.query = "needle"
      await window.model.searchTask?.value
      let view = try await preview(in: window, matching: text, scrolled: true)
      XCTAssertTrue(view.isSelectable)
      let match = (text as NSString).range(of: "needle")
      XCTAssertNotNil(
        view.textStorage?.attribute(.backgroundColor, at: match.location, effectiveRange: nil))
      let layout = try XCTUnwrap(view.layoutManager)
      let glyphs = layout.glyphRange(forCharacterRange: match, actualCharacterRange: nil)
      let rect = layout.boundingRect(forGlyphRange: glyphs, in: try XCTUnwrap(view.textContainer))
      XCTAssertTrue(view.visibleRect.intersects(rect), "\(view.visibleRect), target \(rect)")
    }
  }
}

extension HistorySearchTests {
  func testImageRecognitionKeepsSourceUntilSuccessfulWrite() async throws {
    try await withModel { model, board in
      let image = try sampleClip(kind: .image)
      let store = model.history.store
      try await store.record(image)
      await model.load()
      var events: [String] = []
      model.dismiss = { events.append("close") }
      model.onEditImage = { clip in
        XCTAssertEqual(clip.data, image.data)
        events.append("edit")
      }
      model.imageText = { _ in throw UtilityError.noText }
      await model.act(.recognize, on: model.current)
      XCTAssertTrue(events.isEmpty)
      XCTAssertNotNil(model.error)
      model.imageText = { clip in
        XCTAssertEqual(clip.data, image.data)
        events.append("ocr")
        return "result"
      }
      await model.act(.recognize, on: model.current, initialCount: board.changeCount - 1)
      XCTAssertEqual(events, ["ocr"])
      XCTAssertEqual(board.writes, 0)
      board.rejectWrites = true
      await model.act(.recognize, on: model.current)
      XCTAssertEqual(events, ["ocr", "ocr"])
      XCTAssertNotNil(model.error)
      board.rejectWrites = false
      model.onTextCopied = { text, _ in
        XCTAssertEqual(board.text, text)
        events.append("copied")
      }
      await model.act(.recognize, on: model.current)
      XCTAssertEqual(events, ["ocr", "ocr", "ocr", "copied", "close"])
      XCTAssertEqual(board.text, "result")
      events.removeAll()
      await model.act(.edit, on: model.current)
      XCTAssertEqual(events, ["close", "edit"])
    }
  }

  func testTextLiteralThenSubsequenceThenImageTags() async throws {
    try await withModel { model, _ in
      let store = model.history.store
      try await store.record(.text("image one"))
      try await store.record(.text("i-m-a-g-e"))
      try await store.record(sampleClip(kind: .image))
      await model.load()
      model.query = "image"
      XCTAssertEqual(model.results.map(\.id), model.rows.reversed().map(\.id))
    }
  }

  func testCancelledCommandCannotDeleteOrCopyStillVisibleRow() async throws {
    try await withModel { model, board in
      let store = model.history.store
      try await store.record(.text("A first"))
      await model.load()
      let row = try XCTUnwrap(model.current)
      let copy = model.submit(.copy, on: row)
      let remove = model.submit(.remove, on: row)
      model.query = "first"
      await copy.value
      await remove.value
      XCTAssertEqual(board.writes, 0)
      let saved = try await store.list()
      XCTAssertEqual(saved.map(\.id), [row.id])
    }
  }
}

extension HistorySearchTests {
  func testReturnOnPreviewDoesNotCopyTheSelectedRow() async throws {
    try await withModel { model, board in
      try await model.history.store.record(.text("Keep this row"))
      let window = HistoryWindow(history: model.history, pins: model.pins)
      defer { window.close() }
      await window.model.load()
      window.makeKeyAndOrderFront(nil)
      let text = try await self.preview(in: window, matching: "Keep this row")
      XCTAssertTrue(window.makeFirstResponder(text))
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: "\r",
          charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
      window.sendEvent(event)
      await Task.yield()
      await model.history.flush()
      XCTAssertEqual(board.writes, 0)
      XCTAssertNotNil(window.model.current)
    }
  }
}

extension HistorySearchTests {
  private func press(
    _ code: UInt16, _ text: String, in window: HistoryWindow,
    flags: NSEvent.ModifierFlags = []
  ) throws {
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: text,
        charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    if flags.contains(.command) {
      XCTAssertTrue(window.performKeyEquivalent(with: event))
    } else {
      window.sendEvent(event)
    }
  }

  func testConfirmDuringFullTextSearchUsesTheRequestedResult() async throws {
    try await withModel { model, board in
      let older = String(repeating: "长段", count: 2400) + "needle"
      try await model.history.store.record(.text(older))
      try await model.history.store.record(.text("new needle"))
      try await model.history.store.record(.text("unrelated"))
      for useNumber in [false, true] {
        let window = HistoryWindow(history: model.history, pins: model.pins)
        defer { window.close() }
        await window.model.load()
        let done = expectation(description: "copy completed after the results arrived")
        window.onClose = { done.fulfill() }
        let writes = board.writes
        window.model.query = "needle"
        let search = try XCTUnwrap(window.model.searchTask)
        if useNumber {
          try self.press(19, "2", in: window, flags: .command)
        } else {
          try self.press(125, "\u{f701}", in: window)
          try self.press(36, "\r", in: window)
        }
        await search.value
        await self.fulfillment(of: [done], timeout: 1)
        XCTAssertEqual(board.writes, writes + 1)
        XCTAssertTrue(board.text == older)
      }
    }
  }

  func testDeferredHistoryKeysCannotCopyAfterChanges() async throws {
    try await withModel { model, board in
      try await model.history.store.record(.text(String(repeating: "abc", count: 2000)))
      for change in ["query", "filter", "closed", "clipboard", "missing"] {
        let window = HistoryWindow(history: model.history, pins: model.pins)
        defer { window.close() }
        await window.model.load()
        window.model.query = "abc"
        let task = try XCTUnwrap(window.model.searchTask)
        if change == "missing" {
          try self.press(19, "2", in: window, flags: .command)
        } else {
          try self.press(36, "\r", in: window)
        }
        switch change {
        case "query": window.model.query = "ab"
        case "filter": window.model.filter = .text
        case "closed": window.close()
        case "clipboard": board.external("newer")
        default: break
        }
        await task.value
        await window.model.searchTask?.value
        await Task.yield()
        await model.history.flush()
        XCTAssertEqual(board.writes, 0, change)
      }
    }
  }
}

extension HistorySearchTests {
  func testKeyboardSelectionWhileOpeningAndCopyDoNotRaceTheClipboard() async throws {
    try await withModel { model, board in
      try await model.history.store.record(.text("first"))
      try await model.history.store.record(.text("second"))
      let panel = HistoryWindow(history: model.history, pins: model.pins)
      defer { panel.close() }
      let copied = expectation(description: "confirm after load")
      panel.onClose = { copied.fulfill() }
      try self.press(125, "\u{f701}", in: panel)
      try self.press(36, "\r", in: panel)
      await panel.model.load()
      await self.fulfillment(of: [copied], timeout: 2)
      XCTAssertEqual(board.text, "first")
      XCTAssertEqual(board.writes, 1)
      await model.load()
      let pending = model.submit(.copy, on: model.current)
      board.external("another app")
      await pending.value
      XCTAssertEqual(board.text, "another app")
      XCTAssertEqual(board.writes, 1)
      XCTAssertEqual(model.error, ClipboardError.changed.localizedDescription)
    }
  }

  func testHistoryThumbnailSizesAndRemovalNeverReplaceTheOriginal() async throws {
    try await withModel { model, board in
      let clip = try sampleClip(width: 1240)
      try await model.history.store.record(clip)
      await model.load()
      let row = try XCTUnwrap(model.current)
      for size in [620, 100, 620] {
        let image = try await model.thumbnail(row.id, size: size)
        XCTAssertEqual(image.width, size)
      }
      await model.act(.remove, on: row)
      do {
        _ = try await model.thumbnail(row.id, size: 620)
        XCTFail("A deleted item still has a preview")
      } catch HistoryError.missing {}
      await model.undo()
      let image = try await model.thumbnail(row.id, size: 100)
      XCTAssertEqual(image.width, 100)
      await model.act(.copy, on: model.current)
      XCTAssertEqual(board.items.first?.data(forType: .png), clip.data)
      model.close()
      do {
        _ = try await model.thumbnail(row.id, size: 100)
        XCTFail("A closed panel still returns a preview")
      } catch is CancellationError {}
    }
  }
}

extension HistorySearchTests {
  func testReviewPreservesTheOriginalAndDoesNotCopyOrDismiss() async throws {
    try await withModel { model, board in
      let body = #"{"key":"old"}"#
      try await model.history.store.record(.text(body))
      await model.load()
      var result = ""
      model.dismiss = { XCTFail("Review must preserve the source list") }
      model.onReview = { text, json, allowed in
        result = text
        XCTAssertTrue(json)
        XCTAssertTrue(allowed)
      }
      let row = try XCTUnwrap(model.current)
      await model.act(.review, on: row)
      XCTAssertEqual(result, body)
      XCTAssertEqual(board.writes, 0)
      let old = try await model.history.store.clip(row.id)
      XCTAssertEqual(old.text, body)
      XCTAssertEqual(model.current?.id, row.id)
      XCTAssertFalse(model.reviewing)
    }
  }
}

extension HistorySearchTests {
  func testClosingHistoryCancelsPendingReviewAndDoesNotWrite() async throws {
    try await withModel { model, board in
      try await model.history.store.record(sampleClip(kind: .image))
      await model.load()
      let started = expectation(description: "recognition started")
      var continuation: CheckedContinuation<String, Never>?
      model.imageText = { _ in
        await withCheckedContinuation {
          continuation = $0
          started.fulfill()
        }
      }
      model.onReview = { _, _, _ in XCTFail("A closed history window cannot reopen an editor") }
      let request = model.submit(.review, on: model.current)
      await fulfillment(of: [started], timeout: 3)
      model.close()
      continuation?.resume(returning: "stale result")
      await request.value
      XCTAssertTrue(request.isCancelled)
      XCTAssertFalse(model.reviewing)
      XCTAssertEqual(board.writes, 0)
    }
  }
}
