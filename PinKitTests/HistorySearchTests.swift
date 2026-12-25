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
  func testHoverAfterKeyboardAndSearchRequiresPointerMovement() async throws {
    try await withModel { model, _ in
      for line in ["item 1", "item 2"] { try await model.history.store.record(.text(line)) }
      await model.load()
      let first = try XCTUnwrap(model.current)
      let last = try XCTUnwrap(model.results.last)
      model.step(1)
      model.hover(first.id, at: NSEvent.mouseLocation)
      XCTAssertEqual(model.current?.id, last.id)
      model.query = "item"
      let pt = NSEvent.mouseLocation
      model.hover(last.id, at: pt)
      XCTAssertEqual(model.current?.id, first.id)
      model.hover(last.id, at: CGPoint(x: pt.x + 1, y: pt.y))
      XCTAssertEqual(model.current?.id, last.id)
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
  func testImageMenuActionsDismissBeforeDeliveringOriginalWithoutCopy() async throws {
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
      model.onRecognize = { clip, _ in
        XCTAssertEqual(clip.data, image.data)
        events.append("ocr")
      }
      await model.act(.edit, on: model.current)
      await model.act(.recognize, on: model.current)
      XCTAssertEqual(events, ["close", "edit", "close", "ocr"])
      XCTAssertEqual(board.writes, 0)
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
