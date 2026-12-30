import AppKit
import Carbon.HIToolbox
import Combine
import XCTest

@testable import PinKit

@MainActor final class HistoryCommandTests: XCTestCase {
  private func withHistory(
    _ body: (HistoryModel, TestBoard, HistoryRow, HistoryRow) async throws -> Void
  ) async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let board = TestBoard()
    let history = HistoryService(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    let model = HistoryModel(history: history, pins: PinBoard(clipboard: history.clipboard))
    defer {
      model.close()
      history.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    try await history.store.record(.text("B"))
    try await history.store.record(sampleClip())
    await model.load()
    let image = try XCTUnwrap(model.results.first)
    let text = try XCTUnwrap(model.results.last)
    XCTAssertTrue(image.kind.isImage)
    XCTAssertEqual(text.title, "B")
    try await body(model, board, image, text)
  }

  func testNewCopyWinsWithoutWaitingForRecognitionToStop() async throws {
    enum Input: CaseIterable { case click, shortcut, cancelThenClick, editThenClick }
    for input in Input.allCases {
      try await withHistory { model, board, image, text in
        var reply: CheckedContinuation<String, Never>?
        model.imageText = { _ in await withCheckedContinuation { reply = $0 } }
        var closes = 0
        model.dismiss = { closes += 1 }
        model.onReview = { _, _, _ in XCTFail("Superseded editor opened") }
        model.onTextCopied = { _, _ in XCTFail("Superseded OCR was delivered") }
        let old = model.submit(input == .editThenClick ? .review : .recognize, on: image)
        try await waitUntil { reply != nil }
        if input == .cancelThenClick { model.cancelReview() }
        if input == .shortcut {
          model.confirm(index: 1)
        } else {
          model.submit(.copy, on: text)
        }
        try await waitUntil { board.text == "B" }
        XCTAssertFalse(model.reviewing, "\(input)")
        XCTAssertTrue(old.isCancelled, "\(input)")
        reply?.resume(returning: "A")
        await old.value
        XCTAssertEqual(board.text, "B", "\(input)")
        XCTAssertEqual(board.writes, 1, "\(input)")
        XCTAssertEqual(closes, 1, "\(input)")
        XCTAssertNil(model.failure)
      }
    }
  }

  func testLateErrorCannotChangeNewReviewStateOrMarkAnImageUnavailable() async throws {
    try await withHistory { model, board, image, _ in
      var replies = [CheckedContinuation<String, Error>]()
      model.imageText = { _ in try await withCheckedThrowingContinuation { replies.append($0) } }
      var reviewed: [String] = []
      model.onReview = { text, _, _ in reviewed.append(text) }
      let old = model.submit(.recognize, on: image)
      try await waitUntil { replies.count == 1 }
      let new = model.submit(.review, on: image)
      try await waitUntil { replies.count == 2 }
      replies.first?.resume(throwing: HistoryError.unavailable)
      await old.value
      XCTAssertNil(model.failure)
      XCTAssertEqual(model.current?.unavailable, false)
      XCTAssertTrue(model.reviewing)
      replies.dropFirst().first?.resume(returning: "new draft")
      await new.value
      XCTAssertEqual(reviewed, ["new draft"])
      XCTAssertFalse(model.reviewing)
      XCTAssertEqual(board.writes, 0)
    }
  }

  func testNewestRequestWinsEvenBeforeTheFirstTaskStarts() async throws {
    try await withHistory { model, board, image, text in
      model.imageText = { _ in
        XCTFail("Obsolete recognition started")
        return "A"
      }
      let old = model.submit(.recognize, on: image)
      let firstCopy = model.submit(.copy, on: image)
      let latest = model.submit(.copy, on: text)
      await old.value
      await firstCopy.value
      await latest.value
      XCTAssertEqual(board.text, "B")
      XCTAssertEqual(board.writes, 1)
    }
  }

  func testFailedNewCopyDoesNotReviveOlderOCR() async throws {
    try await withHistory { model, board, image, text in
      var reply: CheckedContinuation<String, Never>?
      model.imageText = { _ in await withCheckedContinuation { reply = $0 } }
      model.dismiss = { XCTFail("Neither action should close the list") }
      let old = model.submit(.recognize, on: image)
      try await waitUntil { reply != nil }
      board.rejectWrites = true
      await model.submit(.copy, on: text).value
      board.rejectWrites = false
      reply?.resume(returning: "A")
      await old.value
      XCTAssertNil(board.text)
      XCTAssertEqual(board.writes, 1)
      XCTAssertEqual(model.error, CaptureError.clipboard.localizedDescription)
    }
  }

  func testExternalCopyWinsWhileAReplacementIsPending() async throws {
    try await withHistory { model, board, image, text in
      var reply: CheckedContinuation<String, Never>?
      model.imageText = { _ in await withCheckedContinuation { reply = $0 } }
      model.dismiss = { XCTFail("A conflict must leave the list open") }
      let old = model.submit(.recognize, on: image)
      try await waitUntil { reply != nil }
      let latest = model.submit(.copy, on: text)
      board.external("copied elsewhere")
      await latest.value
      reply?.resume(returning: "A")
      await old.value
      XCTAssertEqual(board.writes, 0)
      XCTAssertEqual(board.text, "copied elsewhere")
      XCTAssertEqual(model.error, ClipboardError.changed.localizedDescription)
    }
  }

  func testPreviewOrArrowRetiresOCRWithoutWritingOrClosing() async throws {
    for arrow in [false, true] {
      try await withHistory { model, board, image, text in
        var reply: CheckedContinuation<String, Error>?
        model.imageText = { _ in try await withCheckedThrowingContinuation { reply = $0 } }
        model.dismiss = { XCTFail("Preview must not close the list") }
        let old = model.submit(.recognize, on: image)
        try await waitUntil { reply != nil }
        if arrow { model.step(1) } else { model.preview(text.id) }
        XCTAssertFalse(model.reviewing)
        reply?.resume(throwing: HistoryError.missing)
        await old.value
        XCTAssertEqual(board.writes, 0)
        XCTAssertEqual(model.current?.id, text.id)
        XCTAssertEqual(model.results.map(\.id), [image.id, text.id])
        XCTAssertNil(model.failure)
      }
    }
  }

  func testUndoRetiresRecognitionBeforeItCanCopyOrDismiss() async throws {
    for action in [HistoryModel.Action.recognize, .review] {
      try await withHistory { model, board, image, text in
        await model.act(.remove, on: text)
        XCTAssertEqual(model.undoItem?.row.id, text.id)
        var reply: CheckedContinuation<String, Never>?
        model.imageText = { _ in await withCheckedContinuation { reply = $0 } }
        model.dismiss = { XCTFail("Undo must keep the history open") }
        model.onReview = { _, _, _ in XCTFail("A retired editor must not open") }
        let old = model.submit(action, on: image)
        try await waitUntil { reply != nil }
        let undo = model.submitUndo()
        XCTAssertTrue(old.isCancelled)
        reply?.resume(returning: "late")
        await undo.value
        await old.value
        XCTAssertTrue(old.isCancelled)
        XCTAssertEqual(board.writes, 0)
        XCTAssertNil(model.undoItem)
        XCTAssertEqual(model.results.map(\.id), [image.id, text.id])
        let restored = try await model.history.store.clip(text.id)
        XCTAssertEqual(restored.text, "B")
      }
    }
  }

  func testArrowDiscardsNumberShortcutDuringPartialSearch() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let board = TestBoard()
    let history = HistoryService(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    let model = HistoryModel(history: history, pins: PinBoard(clipboard: history.clipboard))
    defer {
      model.close()
      history.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    try await history.store.record(.text(String(repeating: "X", count: 128 * 1024) + "needle"))
    try await history.store.record(.text("second needle"))
    try await history.store.record(.text("first needle"))
    await model.load()
    let second = model.results[1].id
    var step: Task<Void, Never>?
    let observer = model.$selected.dropFirst().sink { id in
      guard id != nil, model.results.count == 2, step == nil else { return }
      step = Task { @MainActor in
        XCTAssertEqual(model.results.count, 2)
        model.confirm(index: 2)
        model.step(1)
        board.external("newer")
      }
    }
    defer { observer.cancel() }
    model.query = "needle"
    await model.searchTask?.value
    let direction = try XCTUnwrap(step)
    await direction.value
    XCTAssertEqual(model.results.count, 3)
    XCTAssertEqual(model.current?.id, second)
    XCTAssertEqual(board.writes, 0)
    XCTAssertEqual(board.text, "newer")
    XCTAssertNil(model.failure, "An abandoned shortcut must not report a clipboard conflict")
  }

  func testLateReviewDoesNotDisplaceAStarOrRemoval() async throws {
    for action in [HistoryModel.Action.star, .remove] {
      try await withHistory { model, board, image, text in
        var reply: CheckedContinuation<String, Never>?
        model.imageText = { _ in await withCheckedContinuation { reply = $0 } }
        model.dismiss = { XCTFail("The retired reader cannot dismiss the panel") }
        let old = model.submit(.recognize, on: image)
        try await waitUntil { reply != nil }
        let mutation = model.submit(action, on: text)
        reply?.resume(returning: "stale")
        await old.value
        await mutation.value
        let saved = try await model.history.store.list()
        if action == .star {
          XCTAssertTrue(saved.contains { $0.id == text.id && $0.star })
        } else {
          XCTAssertFalse(saved.contains { $0.id == text.id })
          XCTAssertEqual(model.undoItem?.row.id, text.id)
        }
        XCTAssertEqual(board.writes, 0)
        XCTAssertNil(model.failure)
      }
    }
  }

  func testChangingSearchScopeRetiresPendingRecognition() async throws {
    enum Change: CaseIterable { case query, filter, source }
    for change in Change.allCases {
      try await withHistory { model, board, image, _ in
        var reply: CheckedContinuation<String, Never>?
        model.imageText = { _ in await withCheckedContinuation { reply = $0 } }
        model.dismiss = { XCTFail("Stale recognition dismissed the panel") }
        let old = model.submit(.recognize, on: image)
        try await waitUntil { reply != nil }
        switch change {
        case .query: model.query = "B"
        case .filter: model.filter = .text
        case .source: model.source = "other.source"
        }
        reply?.resume(returning: "stale")
        await old.value
        XCTAssertTrue(old.isCancelled)
        XCTAssertFalse(model.reviewing)
        XCTAssertEqual(board.writes, 0)
        XCTAssertNil(model.failure)
      }
    }
  }

  func testCancelledCallerReleasesReviewBeforeNoncooperativeOCRCompletes() async throws {
    try await withHistory { model, board, image, _ in
      var reply: CheckedContinuation<String, Never>?
      model.imageText = { _ in await withCheckedContinuation { reply = $0 } }
      let caller = Task { await model.act(.recognize, on: image) }
      try await waitUntil { reply != nil }
      caller.cancel()
      try await waitUntil { !model.reviewing }
      reply?.resume(returning: "late")
      await caller.value
      XCTAssertEqual(board.writes, 0)
      XCTAssertNil(model.failure)
    }
  }

  private func key(_ code: Int, _ text: String, flags: NSEvent.ModifierFlags = []) throws -> NSEvent
  {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: UInt16(code)))
  }

  func testEscapeCancelsRecognitionBeforeClearingTheQuery() async throws {
    _ = NSApplication.shared
    try await withHistory { fixture, board, _, _ in
      let panel = HistoryWindow(history: fixture.history, pins: fixture.pins)
      defer { panel.close() }
      let model = panel.model
      await model.load()
      model.query = "image"
      await model.searchTask?.value
      let row = try XCTUnwrap(model.current)
      var reply: CheckedContinuation<String, Never>?
      model.imageText = { _ in await withCheckedContinuation { reply = $0 } }
      let escape = try key(kVK_Escape, "\u{1b}")
      let read = model.submit(.recognize, on: row)
      try await waitUntil { reply != nil }
      panel.sendEvent(escape)
      XCTAssertTrue(read.isCancelled)
      XCTAssertFalse(model.reviewing)
      XCTAssertEqual(model.query, "image")
      panel.sendEvent(escape)
      XCTAssertEqual(model.query, "")
      reply?.resume(returning: "stale")
      await read.value
      XCTAssertEqual(board.writes, 0)
      XCTAssertNotNil(panel.contentViewController)
    }
  }

  func testInputCompositionDoesNotSubmitNumberOrEditCommands() async throws {
    _ = NSApplication.shared
    try await withHistory { fixture, board, _, text in
      let panel = HistoryWindow(history: fixture.history, pins: fixture.pins)
      defer { panel.close() }
      let model = panel.model
      await model.load()
      model.preview(text.id)
      let editor = NSTextView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
      panel.contentViewController = nil
      panel.contentView = editor
      XCTAssertTrue(panel.makeFirstResponder(editor))
      editor.setMarkedText(
        "s", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertTrue(editor.hasMarkedText())
      let unexpected = expectation(description: "composition should not execute history actions")
      unexpected.isInverted = true
      model.dismiss = { unexpected.fulfill() }
      model.onReview = { _, _, _ in unexpected.fulfill() }
      _ = panel.performKeyEquivalent(with: try key(kVK_ANSI_2, "2", flags: .command))
      _ = panel.performKeyEquivalent(with: try key(kVK_ANSI_E, "e", flags: .command))
      await fulfillment(of: [unexpected], timeout: 0.1)
      XCTAssertEqual(board.writes, 0)
      XCTAssertEqual(model.current?.id, text.id)
    }
  }
}

extension HistoryCommandTests {
  // The oldest result is initially the last indexed hit. A newer match beyond
  // the index boundary moves it to the next page during the final ranking.
  private func withReorderedImage(
    action: HistoryModel.Action, missingOriginal: Bool = false,
    check: (HistoryModel, String, TestBoard, [String]) async throws -> Void
  ) async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let board = TestBoard()
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let file = folder.appending(path: "history.sqlite")
    if missingOriginal {
      addTeardownBlock { try FileManager.default.removeItem(at: folder) }
    }
    let store = HistoryStore(url: missingOriginal ? file : nil)
    let history = HistoryService(defaults: defaults, clipboard: Clipboard(board), store: store)
    let model = HistoryModel(history: history, pins: PinBoard(clipboard: history.clipboard))
    defer {
      model.close()
      history.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    let saved = try await store.record(sampleClip())
    let imageID = try XCTUnwrap(saved)
    try await store.indexCapture(imageID, text: "needle on the image")
    if missingOriginal {
      let assets = HistoryAssets(database: file)
      let folders = try FileManager.default.contentsOfDirectory(
        at: assets.root, includingPropertiesForKeys: nil)
      let asset = try XCTUnwrap(folders.first)
      try FileManager.default.removeItem(at: asset.appending(path: "original"))
    }
    let prefix = String(repeating: "x", count: 600)
    for i in 1..<HistoryStore.pageCount {
      try await store.record(.text("\(prefix) needle \(i)"))
    }
    try await store.record(
      .text(String(repeating: "z", count: HistoryText.indexLimit + 1) + "needle"))
    await model.load()
    let page = HistoryStore.pageCount
    var release: CheckedContinuation<Void, Never>?
    try history.writes.enqueue(.text("barrier"), diskLimit: 1024) { _ in
      await withCheckedContinuation { release = $0 }
    }
    try await waitUntil { release != nil }
    var opened = [String]()
    model.imageText = { [weak model] _ in
      await model?.searchTask?.value
      return "image text"
    }
    model.onReview = { text, _, _ in opened.append(text) }
    var request: Task<Void, Never>?
    let subscription = model.$matches.sink { hits in
      guard request == nil, hits.count == page + 1, model.results.count == page,
        let target = model.results.last, target.id == imageID
      else { return }
      XCTAssertEqual(target.unavailable, missingOriginal)
      request = model.submit(action, on: target)
      if missingOriginal {
        XCTAssertEqual(
          model.current?.id, imageID, "Pin the confirmation target before search resumes")
        XCTAssertEqual(model.discardRequest?.id, imageID)
      }
    }
    model.query = "needle"
    await model.searchTask?.value
    subscription.cancel()
    release?.resume()
    let command = try XCTUnwrap(request)
    await command.value
    await model.searchTask?.value
    try await check(model, imageID, board, opened)
  }

  func testReorderedRemovalCanBeUndoneAfterTheRowLeavesThePage() async throws {
    try await withReorderedImage(action: .remove) { model, id, board, _ in
      let store = model.history.store
      let removed = try await store.snapshot()
      XCTAssertFalse(removed.keys.contains { $0.id == id })
      XCTAssertEqual(model.undoItem?.row.id, id)
      XCTAssertFalse(model.hasMore)
      await model.undo()
      await model.searchTask?.value
      let restored = try await store.snapshot()
      XCTAssertEqual(restored.keys.filter { $0.id == id }.count, 1)
      model.query = ""
      await model.searchTask?.value
      model.extendPage()
      await model.searchTask?.value
      XCTAssertEqual(model.results.last?.id, id)
      XCTAssertEqual(board.writes, 0)
    }
  }

  func testReorderedImageStaysSelectedForRecognitionOrReview() async throws {
    for action in [HistoryModel.Action.recognize, .review] {
      try await withReorderedImage(action: action) { model, id, board, opened in
        XCTAssertEqual(model.current?.id, id)
        XCTAssertEqual(model.results.count, HistoryStore.pageCount + 1)
        XCTAssertEqual(board.writes, action == .recognize ? 1 : 0)
        XCTAssertEqual(opened, action == .review ? ["image text"] : [])
        XCTAssertNil(model.failure)
      }
    }
  }

  func testStaleOffPageRowDoesNotShiftUndoToTheWrongPosition() async throws {
    try await withHistory { fixture, board, image, text in
      let store = fixture.history.store
      for i in 0..<HistoryStore.pageCount { try await store.record(.text("row \(i)")) }
      let model = HistoryModel(history: fixture.history, pins: fixture.pins)
      defer { model.close() }
      await model.load()
      model.extendPage()
      await model.searchTask?.value
      await model.act(.remove, on: text)
      await model.searchTask?.value
      XCTAssertFalse(model.rows.contains { $0.id == image.id })
      _ = try await store.remove(image)
      model.discardStale(image.id)
      XCTAssertEqual(model.undoItem?.index, HistoryStore.pageCount)
      await model.undo()
      await model.searchTask?.value
      model.extendPage()
      await model.searchTask?.value
      XCTAssertEqual(model.results.last?.id, text.id)
      XCTAssertEqual(model.results.count, HistoryStore.pageCount + 1)
      XCTAssertEqual(board.writes, 0)
    }
  }

  func testNewCopyRetiresQueuedImageCommandsBeforeTheirSideEffects() async throws {
    for action in [HistoryModel.Action.pin, .edit, .save] {
      try await withHistory { model, board, image, text in
        // Keep the fixture isolated even if a regression reaches the image read.
        _ = try await model.history.store.remove(image)
        var closes = 0
        model.dismiss = { closes += 1 }
        model.onEditImage = { _ in XCTFail("Unexpected editor") }
        let old = model.submit(action, on: image)
        let copy = model.submit(.copy, on: text)
        XCTAssertTrue(old.isCancelled)
        await old.value
        await copy.value
        XCTAssertEqual(board.text, text.title)
        XCTAssertEqual(board.writes, 1)
        XCTAssertEqual(closes, 1)
        XCTAssertNil(model.failure)
      }
    }
  }

  func testUnavailableImageConfirmationSurvivesReorderingAndIsBoundToItsID() async throws {
    try await withReorderedImage(action: .remove, missingOriginal: true) { model, id, board, _ in
      let store = model.history.store
      let target = try XCTUnwrap(model.discardRequest)
      XCTAssertEqual(target.id, id)
      XCTAssertEqual(model.current?.id, id)
      XCTAssertTrue(target.unavailable)
      let before = try await store.snapshot().keys.map(\.id)
      XCTAssertTrue(before.contains(id))
      await model.act(.discard, on: model.results.first)
      let unchanged = try await store.snapshot().keys.map(\.id)
      XCTAssertEqual(unchanged, before)
      await model.act(.discard, on: target)
      await model.searchTask?.value
      let remaining = try await store.snapshot().keys.map(\.id)
      XCTAssertEqual(remaining, before.filter { $0 != id })
      XCTAssertNil(model.discardRequest)
      XCTAssertEqual(model.results.map(\.id), remaining)
      XCTAssertNotNil(model.current)
      XCTAssertEqual(board.writes, 0)
    }
  }

  func testReorderedConfirmationDoesNotReturnAfterKeyboardCancellation() async throws {
    try await withReorderedImage(action: .remove, missingOriginal: true) { model, id, board, _ in
      let target = try XCTUnwrap(model.discardRequest)
      model.step(-1)
      XCTAssertNil(model.discardRequest)
      await model.act(.discard, on: target)
      let saved = try await model.history.store.snapshot().keys
      XCTAssertTrue(saved.contains { $0.id == id })
      XCTAssertNotEqual(model.current?.id, id)
      XCTAssertEqual(board.writes, 0)
    }
  }

  func testUndoFollowsRestoredRowBeyondTheFirstSearchPage() async throws {
    try await withHistory { fixture, board, _, text in
      let store = fixture.history.store
      for i in 0..<HistoryStore.pageCount { try await store.record(.text("B match \(i)")) }
      let model = HistoryModel(history: fixture.history, pins: fixture.pins)
      defer { model.close() }
      await model.load()
      model.query = "B"
      await model.searchTask?.value
      model.extendPage()
      await model.searchTask?.value
      model.preview(text.id)
      XCTAssertEqual(model.current?.id, text.id)
      await model.act(.remove, on: text)
      await model.searchTask?.value
      await model.undo()
      await model.searchTask?.value
      XCTAssertEqual(model.current?.id, text.id)
      XCTAssertEqual(model.results.last?.id, text.id)
      XCTAssertEqual(board.writes, 0)
    }
  }

  func testDismissedConfirmationCannotInterruptANewerEditor() async throws {
    try await withReorderedImage(action: .remove, missingOriginal: true) { model, _, board, _ in
      let old = try XCTUnwrap(model.discardRequest)
      model.step(-1)
      let next = try XCTUnwrap(model.current)
      var opened = false
      model.onReview = { _, _, _ in opened = true }
      let edit = model.submit(.review, on: next)
      await model.submit(.discard, on: old).value
      await edit.value
      XCTAssertFalse(edit.isCancelled)
      XCTAssertTrue(opened)
      XCTAssertEqual(model.current?.id, next.id)
      XCTAssertEqual(board.writes, 0)
    }
  }
}
