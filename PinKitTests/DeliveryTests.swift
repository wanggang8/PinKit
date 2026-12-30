import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import XCTest

@testable import PinKit

@MainActor
private final class CaptureFixture {
  let board = TestBoard()
  let session: CaptureController
  let settings: Preferences
  let suite = UUID().uuidString
  let defaults: UserDefaults
  let frame: FrozenDisplay
  var alerts: [CaptureController.Alert] = []
  var failures: [String] = []
  var history: HistoryService { settings.history }
  var pins: PinBoard { session.pins }

  init(frame: FrozenDisplay? = nil, store: HistoryStore = HistoryStore(url: nil)) throws {
    defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    self.frame = try frame ?? testFrame()
    settings = Preferences(defaults: defaults, clipboard: Clipboard(board), store: store)
    session = CaptureController(
      settings: settings, pins: PinBoard(clipboard: settings.history.clipboard))
    board.external("sentinel")
    session.freeze = { [source = self.frame] in [source] }
    session.presentAlert = { [weak self] alert in
      self?.alerts.append(alert)
      return .cancel
    }
    history.onFailure = { [weak self] message in self?.failures.append(message) }
  }

  func close() {
    session.finish()
    session.notice.dismiss()
    for pin in pins.windows { pin.close() }
    history.stop()
    settings.shortcut.stop()
    defaults.removePersistentDomain(forName: suite)
  }

  func draw(_ view: CaptureView, _ rect: CGRect) throws {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let p = type == .leftMouseDown ? rect.origin : CGPoint(x: rect.maxX, y: rect.maxY)
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 0,
          windowNumber: XCTUnwrap(view.window).windowNumber, context: nil, eventNumber: 1,
          clickCount: 1, pressure: 1))
      if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
    }
  }

  func select(_ purpose: CaptureController.Purpose = .capture) throws -> CaptureView {
    session.present([frame], purpose: purpose)
    let view = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible }?.canvas)
    try draw(view, frame.display.bounds.insetBy(dx: 5, dy: 5))
    return view
  }

  func waitForDelivery() async throws {
    let task = try XCTUnwrap(session.task)
    await task.value
    await history.flush()
  }
}

@MainActor
final class DeliveryTests: XCTestCase {
  func testEncodingClipboardAndHistoryFailuresAreDistinct() async throws {
    let f = try CaptureFixture(store: HistoryStore(url: nil, maxBytes: 1))
    defer { f.close() }
    f.history.policy.captures = true
    let view = try f.select()
    let original = try XCTUnwrap(view.editor.selection)
    let outside = try XCTUnwrap(Selection(CGRect(x: 600, y: 350, width: 100, height: 100)))
    view.onOutput(outside, .copy)
    try await f.waitForDelivery()
    XCTAssertEqual(f.alerts.map(\.informativeText), [CaptureError.render.localizedDescription])
    XCTAssertEqual(f.board.text, "sentinel")
    XCTAssertEqual(f.board.writes, 0)
    XCTAssertEqual(view.editor.selection, original)
    XCTAssertFalse(view.busy)
    f.board.rejectWrites = true
    view.output(.copy)
    try await f.waitForDelivery()
    XCTAssertEqual(f.board.writes, 1)
    XCTAssertEqual(f.board.lastOptions, .currentHostOnly)
    XCTAssertTrue(f.board.items.isEmpty)
    XCTAssertTrue(f.alerts.last?.informativeText.contains("可能已清空") == true)
    XCTAssertEqual(view.editor.selection, original)
    XCTAssertTrue(f.session.activeCanvas === view)
    XCTAssertFalse(view.busy)
    XCTAssertTrue(f.failures.isEmpty)
    f.board.rejectWrites = false
    view.output(.copy)
    try await f.waitForDelivery()
    XCTAssertEqual(f.board.writes, 2)
    XCTAssertEqual(f.alerts.count, 2)
    XCTAssertEqual(f.failures.count, 1)
    XCTAssertTrue(f.failures.first?.contains("未保存到历史") == true)
    XCTAssertNil(f.session.activeCanvas)
    XCTAssertEqual(
      f.board.items.first?.data(forType: .png), try Renderer.png(f.frame.image, selection: original)
    )
    let rows = try await f.history.store.list()
    XCTAssertTrue(rows.isEmpty)
  }

  func testSaveCancelNoSpaceAndDeniedPreserveEditing() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: url) }
    f.history.policy.captures = true
    let view = try f.select()
    let selection = view.editor.selection
    let key = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: XCTUnwrap(view.window).windowNumber, context: nil, characters: "s",
        charactersIgnoringModifiers: "s", isARepeat: false, keyCode: UInt16(kVK_ANSI_S)))
    f.session.savePNG = { _ in false }
    XCTAssertTrue(view.performKeyEquivalent(with: key))
    try await f.waitForDelivery()
    XCTAssertTrue(f.alerts.isEmpty)
    for failure in [CocoaError(.fileWriteNoPermission), CocoaError(.fileWriteOutOfSpace)] {
      f.session.savePNG = { _ in throw failure }
      XCTAssertTrue(view.performKeyEquivalent(with: key))
      try await f.waitForDelivery()
      XCTAssertEqual(f.alerts.last?.informativeText, failure.localizedDescription)
      XCTAssertEqual(view.editor.selection, selection)
      XCTAssertFalse(view.busy)
    }
    let empty = try await f.history.store.list()
    XCTAssertTrue(empty.isEmpty)
    XCTAssertEqual(f.board.text, "sentinel")
    f.session.savePNG = { data in
      try await ImageOutput.write(data, to: url)
      return true
    }
    XCTAssertTrue(view.performKeyEquivalent(with: key))
    try await f.waitForDelivery()
    let bytes = try Data(contentsOf: url)
    XCTAssertEqual(f.board.text, "sentinel")
    XCTAssertTrue(f.session.activeCanvas === view)
    let saved = try await f.history.store.list()
    XCTAssertEqual(saved.count, 1)
    XCTAssertEqual(saved.first?.kind, .capture)
    view.output(.copy)
    try await f.waitForDelivery()
    XCTAssertEqual(f.board.items.first?.data(forType: .png), bytes)
    XCTAssertEqual(f.board.writes, 1)
    XCTAssertNil(f.session.activeCanvas)
  }

  func testCancelledOCRReturningAfterANewSessionCannotOverwriteIt() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    var result = "previous"
    f.session.onResult = { text, _ in result = text }
    let entered = expectation(description: "recognition suspended")
    var callback: CheckedContinuation<String, Never>?
    f.session.recognizeText = { _, _ in
      await withCheckedContinuation { continuation in
        callback = continuation
        entered.fulfill()
      }
    }
    let first = try f.select()
    first.recognizeSelection()
    let task = try XCTUnwrap(f.session.recognition)
    await fulfillment(of: [entered], timeout: 2)
    f.session.finish()
    let second = try f.select()
    let state = second.editor.selection
    result = "new draft"
    try f.pins.clipboard.copy(.text("new copy"))
    try XCTUnwrap(callback).resume(returning: "stale result")
    await task.value
    XCTAssertTrue(f.session.activeCanvas === second)
    XCTAssertEqual(second.editor.selection, state)
    XCTAssertEqual(f.board.text, "new copy")
    XCTAssertEqual(f.board.writes, 1)
    XCTAssertEqual(result, "new draft")
    XCTAssertNil(f.session.notice.panel)
    XCTAssertFalse(second.busy)
  }
}

extension DeliveryTests {
  func testBilingualRecognitionAndRecoverableFailures() async throws {
    let context = try XCTUnwrap(Renderer.bitmap(width: 800, height: 300))
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 800, height: 300))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    for (text, y) in [("屏幕截图", 176), ("PIN KIT 2026", 48)] {
      (text as NSString).draw(
        at: CGPoint(x: 45, y: y),
        withAttributes: [.font: NSFont.systemFont(ofSize: 68), .foregroundColor: NSColor.black])
    }
    NSGraphicsContext.restoreGraphicsState()
    let frame = FrozenDisplay(
      display: try testFrame(width: 800, height: 300).display,
      image: try XCTUnwrap(context.makeImage()))
    let f = try CaptureFixture(frame: frame)
    defer { f.close() }
    let tools = TextTools(f.pins.clipboard)
    tools.editingJSON = false
    f.session.onResult = { text, _ in tools.result = text }
    let standalone = try f.select(.ocr)
    let first = try XCTUnwrap(f.session.recognition)
    await first.value
    let lines = tools.result.components(separatedBy: "\n")
    XCTAssertTrue(
      lines.first?.replacingOccurrences(of: " ", with: "").contains("屏幕截图") == true, tools.result)
    XCTAssertTrue(lines.last?.contains("2026") == true, tools.result)
    XCTAssertEqual(f.board.writes, 1)
    XCTAssertEqual(f.board.text, tools.result)
    XCTAssertFalse(standalone.window?.isVisible == true)
    tools.content = "校对后的结果"
    let failed = try f.select()
    f.session.recognizeText = { _, _ in throw CaptureError.render }
    failed.recognizeSelection()
    await f.session.recognition?.value
    XCTAssertEqual(tools.content, "校对后的结果")
    XCTAssertEqual(f.board.writes, 1)
    XCTAssertTrue(f.session.activeCanvas === failed)
    f.session.recognizeText = { _, _ in "可以找回的新文本" }
    f.board.rejectWrites = true
    failed.recognizeSelection()
    await f.session.recognition?.value
    XCTAssertEqual(f.board.writes, 2)
    XCTAssertNil(f.board.text)
    XCTAssertEqual(tools.content, "可以找回的新文本")
    XCTAssertTrue(f.session.notice.panel?.isVisible == true)
    f.board.rejectWrites = false
    let applied1 = await tools.apply(format: false, copy: true)
    XCTAssertTrue(applied1)
    XCTAssertEqual(f.board.text, "可以找回的新文本")
  }

  func testOCRFromToolbarAndMenuPreservesRedoAndBlankDoesNotReplaceResult() async throws {
    let frame = FrozenDisplay(
      display: try testFrame(width: 780, height: 180).display,
      image: try ToolTests.recognitionCard())
    let f = try CaptureFixture(frame: frame)
    defer { f.close() }
    let view = try f.select()
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    let tools = TextTools(f.pins.clipboard)
    f.session.onResult = { text, _ in tools.result = text }
    f.history.policy.copies = true
    bar.send(.tool(.rectangle))
    try f.draw(view, CGRect(x: 50, y: 50, width: 324, height: 65))
    bar.send(.tool(.arrow))
    try f.draw(view, CGRect(x: 182, y: 72, width: 91, height: 33))
    bar.send(.undo)
    let state = try XCTUnwrap(view.editor.selection)
    XCTAssertEqual(state.marks.count, 1)
    let recognize = f.session.recognizeText
    bar.send(.ocr)
    await f.session.recognition?.value
    XCTAssertEqual(f.board.writes, 1)
    XCTAssertTrue(tools.result.contains("2026"))
    XCTAssertNil(f.session.activeCanvas)
    XCTAssertTrue(f.session.canRestoreDraft)
    f.session.restoreDraft()
    let restored = try XCTUnwrap(f.session.activeCanvas)
    XCTAssertTrue(restored.editor.canRedo)
    XCTAssertEqual(restored.editor.selection?.marks.count, 1)
    try XCTUnwrap(restored.toolbar.controls as? CaptureBar).send(.redo)
    XCTAssertEqual(restored.editor.selection?.marks.count, 2)
    f.session.start(.ocr)
    await f.session.recognition?.value
    XCTAssertNil(f.session.activeCanvas)
    XCTAssertEqual(f.board.writes, 2)
    await f.history.flush()
    let rows = try await f.history.store.list()
    XCTAssertEqual(rows.map(\.title), [tools.result])
    let result = tools.result
    f.session.recognizeText = recognize
    f.session.finish()
    let blank = try testFrame()
    f.session.present([blank], purpose: .capture)
    let canvas = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible }?.canvas)
    try f.draw(canvas, CGRect(x: 20, y: 20, width: 260, height: 120))
    canvas.recognizeSelection()
    await f.session.recognition?.value
    XCTAssertEqual(tools.result, result)
    XCTAssertEqual(f.board.writes, 2)
    XCTAssertFalse(canvas.busy)
    tools.editingJSON = false
    tools.content += " 校对"
    XCTAssertEqual(tools.result, result + " 校对")
  }

  func testNewCaptureRequiresDiscardIncludingUncommittedText() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let view = try f.select()
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.text))
    try f.draw(view, CGRect(x: 35, y: 55, width: 1, height: 1))
    let editor = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
    editor.stringValue = "未确认文字"
    let state = view.editor.selection
    f.session.start()
    XCTAssertNil(f.session.task)
    let alert = try XCTUnwrap(f.alerts.first)
    XCTAssertEqual(alert.buttons.count, 2)
    XCTAssertEqual(alert.buttons.first?.title, "继续编辑")
    XCTAssertEqual(alert.buttons.first?.keyEquivalent, "\r")
    XCTAssertEqual(alert.buttons.first?.hasDestructiveAction, false)
    XCTAssertEqual(alert.buttons.last?.title, "放弃并新截")
    XCTAssertEqual(alert.buttons.last?.keyEquivalent, "")
    XCTAssertTrue(alert.buttons.last?.hasDestructiveAction == true)
    XCTAssertEqual(view.editor.selection, state)
    XCTAssertEqual(editor.stringValue, "未确认文字")
    XCTAssertTrue(editor.superview === view)
    f.session.presentAlert = { _ in .alertFirstButtonReturn }
    f.session.start()
    XCTAssertNil(f.session.task)
    XCTAssertTrue(f.session.activeCanvas === view)
    f.session.presentAlert = { _ in .alertSecondButtonReturn }
    f.session.start()
    try await f.waitForDelivery()
    XCTAssertNil(f.session.activeCanvas)
    XCTAssertFalse(view.window?.isVisible == true)
    XCTAssertEqual(f.board.text, "sentinel")
  }

  func testTwoHistoryPinsResumeAndClosePreserveAnnotation() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let view = try f.select()
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.ellipse))
    try f.draw(view, CGRect(x: 100, y: 100, width: 90, height: 80))
    let marked = try XCTUnwrap(view.editor.selection)
    XCTAssertEqual(marked.marks.count, 1)
    for width in [720, 800] { try await f.history.store.record(sampleClip(width: width)) }
    f.pins.onReturn = { [weak session = f.session] in session?.resume() }
    for index in 0...1 {
      let panel = HistoryWindow(history: f.history, pins: f.pins)
      await panel.model.load()
      let rows = panel.model.results
      XCTAssertEqual(rows.count, 2)
      let row = try XCTUnwrap(rows.dropFirst(index).first)
      await panel.model.act(.pin, on: row)
      XCTAssertNil(panel.contentViewController)
    }
    XCTAssertEqual(f.pins.windows.count, 2)
    f.session.resume()
    XCTAssertEqual(view.editor.selection, marked)
    XCTAssertTrue(view.window?.firstResponder === view)
    for pin in f.pins.windows { pin.close() }
    XCTAssertTrue(f.pins.windows.isEmpty)
    XCTAssertTrue(f.session.activeCanvas === view)
    XCTAssertEqual(view.editor.selection, marked)
    XCTAssertEqual(f.board.text, "sentinel")
    XCTAssertEqual(f.board.writes, 0)
  }
}

extension DeliveryTests {
  func testHiddenHandlesAllowDrawingAtEveryCorner() throws {
    let f = try CaptureFixture(frame: testFrame(width: 840, height: 520))
    defer { f.close() }
    f.session.present([f.frame], purpose: .capture)
    let view = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible }?.canvas)
    let rect = view.bounds
    try f.draw(view, rect)
    view.layoutSubtreeIfNeeded()
    let original = try XCTUnwrap(view.editor.selection)
    XCTAssertEqual(original.rect, rect)
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    try XCTUnwrap(bar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "标注" })
      .performClick(nil)
    view.layoutSubtreeIfNeeded()
    for name in ["标注颜色", "复制图片 ⌘C"] {
      let button = try XCTUnwrap(bar.subviews.first { $0.toolTip == name })
      let p = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: view)
      XCTAssertTrue(view.hitTest(view.convert(p, to: view.superview)) === button)
    }
    let covered = CGPoint(x: view.toolbar.frame.midX, y: view.toolbar.frame.midY)
    bar.send(.tool(.pencil))
    func toggle() throws {
      view.keyDown(
        with: try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: XCTUnwrap(view.window).windowNumber, context: nil, characters: "h",
            charactersIgnoringModifiers: "h", isARepeat: false, keyCode: UInt16(kVK_ANSI_H))))
      view.layoutSubtreeIfNeeded()
    }
    try toggle()
    XCTAssertTrue(view.toolbar.isHidden)
    try f.draw(view, CGRect(origin: covered, size: CGSize(width: 12, height: 10)))
    XCTAssertEqual(view.editor.selection?.marks.count, 1)
    for corner in [Handle.nw, .ne, .se, .sw] {
      let start = corner.point(in: rect.insetBy(dx: 2, dy: 2))
      try f.draw(view, CGRect(origin: start, size: CGSize(width: 36, height: 28)))
      XCTAssertEqual(view.editor.selection?.rect, rect, "\(corner)")
    }
    let marked = try XCTUnwrap(view.editor.selection)
    XCTAssertEqual(marked.marks.count, 5)
    try toggle()
    XCTAssertFalse(view.toolbar.isHidden)
    XCTAssertEqual(view.editor.selection, marked)
    XCTAssertTrue(view.editor.canUndo)
  }

  func testPWithPreviousImagePinsCurrentSelection() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let old = try sampleClip(kind: .image, width: 700)
    try f.pins.clipboard.copy(old)
    let view = try f.select()
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.arrow))
    try f.draw(view, CGRect(x: 60, y: 80, width: 260, height: 120))
    let current = try Renderer.png(f.frame.image, selection: XCTUnwrap(view.editor.selection))
    let panel = try XCTUnwrap(view.window)
    panel.sendEvent(
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: panel.windowNumber, context: nil, characters: "p",
          charactersIgnoringModifiers: "p", isARepeat: false, keyCode: UInt16(kVK_ANSI_P))))
    try await f.waitForDelivery()
    XCTAssertEqual(f.pins.windows.first?.clip.data, current)
    XCTAssertEqual(f.board.items.first?.data(forType: .png), old.data)
    XCTAssertEqual(f.board.writes, 1)
    XCTAssertNil(f.session.activeCanvas)
    try await f.pins.paste()
    XCTAssertEqual(f.pins.windows.last?.clip.data, old.data)
    XCTAssertEqual(f.board.writes, 1)
  }
}

extension DeliveryTests {
  func testPinCreationFailurePausedOutputAndCancelledDelivery() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    f.history.policy.captures = true
    let view = try f.select()
    let original = view.editor.selection
    let screen = f.pins.targetScreen
    f.pins.targetScreen = { nil }
    f.session.pin()
    try await f.waitForDelivery()
    XCTAssertEqual(f.alerts.last?.informativeText, CaptureError.displayChanged.localizedDescription)
    XCTAssertTrue(f.pins.windows.isEmpty)
    XCTAssertEqual(f.session.activeCanvas?.editor.selection, original)
    f.pins.targetScreen = screen
    f.session.pin()
    let pending = try XCTUnwrap(f.session.task)
    f.session.finish()
    await pending.value
    XCTAssertTrue(f.pins.windows.isEmpty)
    for policy in [HistoryPolicy(), HistoryPolicy(captures: true, paused: true)] {
      f.history.policy = policy
      let canvas = try f.select()
      let file = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString + ".png")
      defer { try? FileManager.default.removeItem(at: file) }
      f.session.savePNG = { data in
        try await ImageOutput.write(data, to: file)
        return true
      }
      canvas.output(.save)
      try await f.waitForDelivery()
      f.session.pin()
      try await f.waitForDelivery()
      let pin = try XCTUnwrap(f.pins.windows.first)
      XCTAssertEqual(pin.clip.data, try Data(contentsOf: file))
      pin.close()
    }
    let rows = try await f.history.store.list()
    XCTAssertTrue(rows.isEmpty)
    XCTAssertEqual(f.board.text, "sentinel")
    XCTAssertEqual(f.board.writes, 0)
  }

  func testSaveAndPinSurviveHistoryFailure() async throws {
    let f = try CaptureFixture(store: HistoryStore(url: nil, maxBytes: 1))
    defer { f.close() }
    f.history.policy.captures = true
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: file) }
    let view = try f.select()
    f.session.savePNG = { data in
      try await ImageOutput.write(data, to: file)
      return true
    }
    view.output(.save)
    try await f.waitForDelivery()
    XCTAssertTrue(f.history.issue?.contains("未保存到历史") == true)
    f.session.pin()
    try await f.waitForDelivery()
    XCTAssertEqual(f.pins.windows.first?.clip.data, try Data(contentsOf: file))
    XCTAssertEqual(f.board.text, "sentinel")
    XCTAssertEqual(f.board.writes, 0)
    let rows = try await f.history.store.list()
    XCTAssertTrue(rows.isEmpty)
    XCTAssertTrue(f.history.issue?.contains("未保存到历史") == true)
  }
}

extension DeliveryTests {
  func testPermissionDenialRecoveryAndFailedFreezeNeverCopy() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    var permitted = false
    let access = ScreenCapture()
    var requests = 0
    f.session.freeze = { [frame = f.frame] in
      try access.authorize(
        preflight: { permitted },
        request: {
          requests += 1
          return false
        })
      return [frame]
    }
    for allowed in [false, true, false] {
      permitted = allowed
      f.session.start()
      try await f.waitForDelivery()
      let overlays = NSApp.windows.compactMap { $0 as? CapturePanel }.filter(\.isVisible)
      XCTAssertEqual(overlays.count, allowed ? 1 : 0)
      if allowed {
        let overlay = try XCTUnwrap(overlays.first)
        overlay.canvas.cancelOperation(nil)
        XCTAssertFalse(overlay.isVisible)
      } else {
        XCTAssertTrue(f.alerts.isEmpty)
        XCTAssertNil(f.session.notice.panel)
      }
    }
    XCTAssertEqual(requests, 2)
    f.session.freeze = {
      throw NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
    }
    f.session.start()
    try await f.waitForDelivery()
    XCTAssertTrue(f.alerts.isEmpty)
    f.session.freeze = { throw CaptureError.missingApplication }
    f.session.start()
    try await f.waitForDelivery()
    XCTAssertEqual(
      f.alerts.last?.informativeText, CaptureError.missingApplication.localizedDescription)
    XCTAssertEqual(f.board.text, "sentinel")
    let tools = TextTools(f.pins.clipboard)
    tools.json = "{\"offline\":true}"
    let applied2 = await tools.apply(format: true, copy: true)
    XCTAssertTrue(applied2)
    XCTAssertEqual(f.board.writes, 1)
    XCTAssertEqual(f.board.text, tools.json)
  }

  func testAbortInFlightCaptureAndRetry() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let started = expectation(description: "freeze pending")
    var release: CheckedContinuation<[FrozenDisplay], Never>?
    f.session.freeze = {
      await withCheckedContinuation {
        release = $0
        started.fulfill()
      }
    }
    f.session.start()
    let task = try XCTUnwrap(f.session.task)
    await fulfillment(of: [started], timeout: 2)
    f.session.finish()
    try XCTUnwrap(release).resume(returning: [f.frame])
    await task.value
    XCTAssertNil(f.session.activeCanvas)
    XCTAssertNil(f.session.task)
    XCTAssertTrue(f.alerts.isEmpty)
    XCTAssertEqual(f.board.writes, 0)
    XCTAssertFalse(NSApp.windows.contains { $0 is CapturePanel && $0.isVisible })
    f.session.freeze = { [source = f.frame] in [source] }
    f.session.start()
    try await f.waitForDelivery()
    XCTAssertTrue(NSApp.windows.contains { $0 is CapturePanel && $0.isVisible })
  }

  func testEachCopyTriggerWritesOnceAndResizeNeverQuickCopies() async throws {
    enum Trigger: CaseIterable { case button, enter, shortcut, doubleClick, quick }
    let f = try CaptureFixture()
    defer { f.close() }
    for (index, trigger) in Trigger.allCases.enumerated() {
      f.settings.quick = trigger == .quick
      let view = try f.select()

      let panel = try XCTUnwrap(view.window)
      if trigger != .quick {
        XCTAssertNil(f.session.task)
        f.settings.quick = true
        try f.draw(view, CGRect(x: 635, y: 395, width: 5, height: 5))
        XCTAssertNil(f.session.task)
        XCTAssertEqual(view.editor.selection?.rect.maxX, 640)
        f.settings.quick = false
      }
      let expected = try Renderer.png(f.frame.image, selection: XCTUnwrap(view.editor.selection))
      switch trigger {
      case .button:
        let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
        try XCTUnwrap(bar.subviews.compactMap { $0 as? NSButton }.first { $0.title == "复制图片" })
          .performClick(nil)
      case .enter, .shortcut:
        let isEnter = trigger == .enter
        let key = isEnter ? "\r" : "c"
        let event = try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: isEnter ? [] : .command, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false,
            keyCode: UInt16(isEnter ? kVK_Return : kVK_ANSI_C)))
        if isEnter {
          panel.sendEvent(event)
        } else {
          XCTAssertTrue(panel.performKeyEquivalent(with: event))
        }
      case .doubleClick:
        view.mouseDown(
          with: try XCTUnwrap(
            NSEvent.mouseEvent(
              with: .leftMouseDown, location: .init(x: 200, y: 200), modifierFlags: [],
              timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
              clickCount: 2, pressure: 1)))
      case .quick: break
      }
      try await f.waitForDelivery()
      XCTAssertEqual(f.board.writes, index + 1)
      XCTAssertEqual(f.board.lastOptions, .currentHostOnly)
      XCTAssertEqual(f.board.items.first?.data(forType: .png), expected)
      XCTAssertFalse(panel.isVisible)
    }
  }
}

extension DeliveryTests {
  func testMosaicIsOpaqueForRecognitionAndDoesNotChangeExport() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let view = try f.select()
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.mosaic))
    try f.draw(view, CGRect(x: 42, y: 44, width: 126, height: 68))
    let original = try XCTUnwrap(view.editor.selection)
    let before = try Renderer.png(f.frame.image, selection: original)
    let origin = original.rect.origin
    f.session.recognizeText = { image, rect in
      let masked = try ColorSampler.hex(
        image, at: CGPoint(x: rect.minX + 60 - origin.x, y: rect.minY + 60 - origin.y))
      XCTAssertEqual(masked, "#000000")
      XCTAssertEqual(
        try ColorSampler.hex(image, at: CGPoint(x: rect.minX + 10, y: rect.minY + 10)), "#FF0000")
      return "visible text"
    }
    bar.send(.ocr)
    await f.session.recognition?.value
    XCTAssertEqual(f.board.text, "visible text")
    XCTAssertEqual(
      try Renderer.png(f.frame.image, selection: XCTUnwrap(view.editor.selection)), before)
  }

  func testCopyCannotClobberNewerClipboardDuringEncoding() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let view = try f.select()
    view.output(.copy)
    f.board.external("newer")
    try await f.waitForDelivery()
    XCTAssertEqual(f.board.text, "newer")
    XCTAssertEqual(f.board.writes, 0)
    XCTAssertTrue(f.session.activeCanvas === view)
    XCTAssertFalse(view.busy)
    XCTAssertNotNil(f.session.notice.panel)
  }

  func testPendingReshootDisablesOldCanvasAndRestoresAfterFailure() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let view = try f.select()
    let saved = view.editor.selection
    f.session.freeze = { throw CaptureError.permission }
    f.session.start()
    XCTAssertTrue(view.busy)
    try f.draw(view, CGRect(x: 30, y: 40, width: 80, height: 90))
    XCTAssertEqual(view.editor.selection, saved)
    await f.session.task?.value
    XCTAssertFalse(view.busy)
    XCTAssertTrue(f.session.activeCanvas === view)
    XCTAssertEqual(view.editor.selection, saved)
  }
}

extension DeliveryTests {
  func testScrollToolbarCancelDiscardsFramesAndRestoresPins() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let view = try f.select()
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    var started = false
    f.session.scrollSource = { _, rect in
      XCTAssertEqual(rect, view.editor.selection?.rect)
      started = true
      try await Task.sleep(for: .seconds(5))
      throw CaptureError.render
    }
    let button = try XCTUnwrap(bar.subviews.first { $0.toolTip == "滚动截图" } as? NSButton)
    button.performClick(nil)
    let released = { [weak session = f.session.scrolling] in session == nil }
    XCTAssertFalse(released())
    for _ in 0..<30 where !started { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(started)
    XCTAssertTrue(f.pins.hidden)
    let controls = try XCTUnwrap(
      NSApp.windows.first { $0.isVisible && $0.level == .pinKitCapture && $0.canBecomeKey })
    controls.sendEvent(
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero,
          modifierFlags: [], timestamp: 0, windowNumber: controls.windowNumber, context: nil,
          characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
          keyCode: UInt16(kVK_Escape))))
    for _ in 0..<30 where !released() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(released())
    XCTAssertFalse(controls.isVisible)
    XCTAssertFalse(f.pins.hidden)
    XCTAssertFalse(f.pins.capturing)
    XCTAssertEqual(f.board.text, "sentinel")
    XCTAssertEqual(f.board.writes, 0)
    XCTAssertTrue(f.alerts.isEmpty)
  }

  func testScrollToolbarPreservesExistingMarks() throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let view = try f.select()
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.arrow))
    try f.draw(view, CGRect(x: 80, y: 50, width: 180, height: 90))
    let before = try XCTUnwrap(view.editor.selection)
    XCTAssertEqual(before.marks.count, 1)
    bar.send(.scroll)
    XCTAssertNil(f.session.scrolling)
    XCTAssertEqual(view.editor.selection, before)
    XCTAssertNotNil(f.session.notice.panel)
    XCTAssertEqual(f.board.writes, 0)
  }
}

extension DeliveryTests {
  func testDisplayChangeDuringScrollStartupCancelsCaptureWithoutPublishing() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    let view = try f.select()
    var started = false
    f.session.scrollSource = { _, _ in
      started = true
      try await Task.sleep(for: .seconds(3))
      throw CaptureError.render
    }
    view.onScroll()
    for _ in 0..<40 where !started { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertTrue(started)
    f.session.displaysChanged()
    XCTAssertNil(f.session.scrolling)
    XCTAssertFalse(f.pins.hidden)
    XCTAssertFalse(f.pins.capturing)
    XCTAssertEqual(f.alerts.count, 1)
    XCTAssertEqual(f.alerts.last?.informativeText, CaptureError.displayChanged.localizedDescription)
    XCTAssertEqual(f.board.text, "sentinel")
    XCTAssertEqual(f.board.writes, 0)
  }
}

extension DeliveryTests {
  func testPlainOCRReturnsButEditingAndMarkedSelectionsStayRecoverable() async throws {
    let f = try CaptureFixture()
    defer { f.close() }
    f.session.recognizeText = { _, _ in "recognized" }
    var reviewing: CaptureView?
    f.session.reviewResult = { reviewing = $0 }
    let view = try f.select()
    view.recognizeSelection(edit: true)
    await f.session.recognition?.value
    XCTAssertTrue(reviewing === view)
    XCTAssertEqual(f.board.writes, 0)
    f.session.returnFromText(view, copied: false)
    XCTAssertTrue(f.session.activeCanvas === view)
    view.recognizeSelection()
    await f.session.recognition?.value
    XCTAssertEqual(f.board.text, "recognized")
    XCTAssertEqual(f.board.writes, 1)
    XCTAssertNil(f.session.activeCanvas)
  }
}
