import AppKit
import Carbon.HIToolbox
import XCTest

@testable import PinKit

@MainActor final class InteractionTests: XCTestCase {
  func testMoreMenuKeepsReviewSelectionAndSaveReachable() throws {
    let language = LanguageSettings.shared
    let previous = language.selection
    defer { language.apply(previous) }
    let bar = CaptureBar()
    var commands: [String] = []
    bar.send = { command in
      switch command {
      case .editOCR: commands.append("edit")
      case .selectOCR: commands.append("select")
      case .save: commands.append("save")
      default: XCTFail("Unexpected action")
      }
    }
    for locale in [AppLanguage.chinese, .english] {
      language.apply(locale)
      commands.removeAll()
      let menu = bar.makeMoreMenu()
      for title in [tr("编辑文字…"), tr("在图上选字"), tr("保存 PNG…")] {
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == title }))
      }
      XCTAssertEqual(commands, ["edit", "select", "save"])
    }
  }

  func testReviewDoesNotWriteUntilExplicitCopyAndProtectsPrivateText() async throws {
    let board = TestBoard()
    board.external("original")
    let tools = TextTools(Clipboard(board))
    tools.editingJSON = false
    tools.receiveOCR("sample\ntext", canRecord: false)
    XCTAssertEqual(board.text, "original")
    XCTAssertEqual(board.writes, 0)
    tools.mergeLines()
    XCTAssertTrue(tools.copyCurrent())
    XCTAssertEqual(board.writes, 1)
    XCTAssertEqual(board.text, "sample text")
    XCTAssertFalse(Clipboard.allowed(try XCTUnwrap(board.items.first), excluding: []))
  }

  func testCopyAfterCompactDoesNotReformatOrWriteTwice() async {
    let board = TestBoard()
    let tools = TextTools(Clipboard(board))
    tools.json = #"{ "count": 12345678901234567890, "value": " a  b " }"#
    let formatted = await tools.apply(format: true, copy: false, compact: true)
    XCTAssertTrue(formatted)
    XCTAssertEqual(board.writes, 0)
    XCTAssertTrue(tools.copyCurrent())
    XCTAssertEqual(board.text, #"{"count":12345678901234567890,"value":" a  b "}"#)
    tools.json = ""
    XCTAssertFalse(tools.copyCurrent())
    XCTAssertEqual(board.writes, 1)
    tools.json = "not empty"
    board.rejectWrites = true
    XCTAssertFalse(tools.copyCurrent())
    XCTAssertNotNil(tools.failure)
    XCTAssertEqual(tools.json, "not empty")
  }

  func testOnlyCompleteOCRIsReused() async throws {
    let store = HistoryStore(url: nil)
    let saved = try await store.record(sampleClip(kind: .capture))
    let id = try XCTUnwrap(saved)
    try await store.indexCapture(id, text: "all text")
    let clip = try await store.clip(id)
    XCTAssertTrue(clip.hasFullRecognition)
    let board = TestBoard()
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let prefs = Preferences(defaults: defaults, clipboard: Clipboard(board), store: store)
    defer { prefs.history.stop() }
    let session = CaptureController(
      settings: prefs, pins: PinBoard(clipboard: prefs.history.clipboard))
    var calls = 0
    session.recognizeClip = { _ in
      calls += 1
      return "recognize again"
    }
    let first = try await session.imageText(clip)
    XCTAssertEqual(first, "all text")
    XCTAssertEqual(calls, 0)
    let huge = String(repeating: "x", count: HistoryText.indexLimit) + "\u{301}tail"
    try await store.indexCapture(id, text: huge)
    let partial = try await store.clip(id)
    XCTAssertFalse(partial.hasFullRecognition)
    let second = try await session.imageText(partial)
    XCTAssertEqual(second, "recognize again")
    XCTAssertEqual(calls, 1)
    XCTAssertEqual(board.writes, 0)
  }

  func testRecognizedLinesHaveNormalizedCoordinates() async throws {
    let card = try ToolTests.recognitionCard()
    let lines = try await TextRecognizer().regions(
      card, rect: CGRect(x: 0, y: 0, width: card.width, height: card.height))
    XCTAssertTrue(lines.map(\.text).joined().contains("2026"))
    let area = CGRect(x: 20, y: 40, width: 390, height: 90)
    for line in lines {
      let rect = line.frame(in: area)
      XCTAssertTrue(area.intersects(rect))
      XCTAssertGreaterThan(rect.width, 0)
      XCTAssertGreaterThan(rect.height, 0)
    }
  }
}

extension InteractionTests {
  func testImageSelectionRequiresExplicitCopyAndStaysOnFailure() throws {
    _ = NSApplication.shared
    let regions = ["page", "line two", "第三行"].enumerated().map { i, text in
      TextRecognizer.Region(
        text: text, rect: CGRect(x: 0, y: CGFloat(i) / 3, width: 1, height: 0.25))
    }
    let picker = TextRegions(frame: CGRect(x: 0, y: 0, width: 420, height: 220), regions: regions)
    picker.area = picker.bounds
    picker.clipArea = picker.bounds
    picker.position(in: picker.bounds)
    var result = ""
    var exits = 0
    var success = false
    picker.deliver = { text, action in
      XCTAssertEqual(action, .finish)
      result = text
      return success
    }
    picker.onExit = { exits += 1 }
    func key(_ code: Int, _ flags: NSEvent.ModifierFlags = []) throws {
      picker.keyDown(
        with: try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
            keyCode: UInt16(code))))
    }
    try key(kVK_Return)
    XCTAssertEqual(picker.selectedText, "")
    XCTAssertEqual(result, "")
    try key(kVK_DownArrow)
    try key(kVK_DownArrow)
    try key(kVK_DownArrow, .shift)
    XCTAssertEqual(result, "")
    try key(kVK_Return)
    XCTAssertEqual(result, "line two\n第三行")
    XCTAssertEqual(exits, 0)
    success = true
    try key(kVK_Return)
    XCTAssertEqual(exits, 1)
  }
}

extension InteractionTests {
  private func key(_ code: Int, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
        keyCode: UInt16(code)))
  }

  func testLastLineRemainsClickableAndSelectionIsExplicitInBothLanguages() throws {
    _ = NSApplication.shared
    let language = LanguageSettings.shared
    let previous = language.selection
    defer { language.apply(previous) }
    for width in [356, 640, 1024, 1280, 1440] {
      let frame = try testFrame(width: width, height: 720)
      let view = CaptureView(frame: frame)
      let window = NSPanel(
        contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = view
      defer { window.close() }
      view.restoreRegion(try XCTUnwrap(Selection(view.bounds)))
      let rows = [
        TextRecognizer.Region(
          text: "first", rect: CGRect(x: 0.2, y: 0.08, width: 0.60, height: 0.03)),
        TextRecognizer.Region(
          text: "last", rect: CGRect(x: 0.2, y: 0.94, width: 0.60, height: 0.04)),
      ]
      var copied = [String]()
      view.pickText(rows) { text, _ in
        copied.append(text)
        return true
      }
      let picker = try XCTUnwrap(view.subviews.compactMap { $0 as? TextRegions }.first)
      try picker.keyDown(with: key(kVK_Return))
      XCTAssertTrue(copied.isEmpty)
      for locale in [AppLanguage.chinese, .english] {
        language.apply(locale)
        view.layoutSubtreeIfNeeded()
        let bar = try XCTUnwrap(picker.subviews.compactMap { $0 as? ToolbarSurface }.first)
        let buttons = bar.controls.subviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.map(\.title), [tr("返回选区"), tr("编辑文字"), tr("复制选中")])
        XCTAssertEqual(buttons[1].imagePosition, .imageOnly)
        XCTAssertEqual(buttons[2].isHidden, picker.selectedText.isEmpty)
        XCTAssertTrue(view.bounds.contains(bar.frame), "\(width) \(locale) \(bar.frame)")
        for b in buttons {
          XCTAssertEqual(b.accessibilityLabel(), b.title)
          XCTAssertTrue(bar.controls.bounds.contains(b.frame))
        }
        XCTAssertFalse(picker.clipArea.intersects(bar.frame))
        let last = rows[1].frame(in: picker.area)
        let pt = CGPoint(x: last.midX + last.width / 4, y: last.midY)
        XCTAssertTrue(view.hitTest(picker.convert(pt, to: view.superview)) === picker)
        picker.mouseDown(
          with: try XCTUnwrap(
            NSEvent.mouseEvent(
              with: .leftMouseDown, location: picker.convert(pt, to: nil), modifierFlags: [],
              timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
              clickCount: 1, pressure: 1)))
        XCTAssertEqual(picker.selectedText, "last")
        XCTAssertTrue(buttons.allSatisfy { !$0.isHidden && $0.isEnabled })
      }
      XCTAssertTrue(picker.performKeyEquivalent(with: try key(kVK_ANSI_C, modifiers: .command)))
      XCTAssertTrue(view.selectingText)
      picker.keyDown(with: try key(kVK_Return))
      XCTAssertEqual(copied, ["last", "last"])
      XCTAssertFalse(view.selectingText)
      XCTAssertFalse(window.isVisible)
    }
  }

  func testLongImageKeysStayInVisibleLinesAndManualScrollClearsHiddenSelection() throws {
    _ = NSApplication.shared
    let frame = try testFrame(width: 1000, height: 3400)
    let view = CaptureView(
      frame: FrozenDisplay(
        display: Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 1024, height: 768), scale: 1),
        image: frame.image))
    view.selectLongImage()
    let lines = [
      TextRecognizer.Region(text: "top", rect: CGRect(x: 0.2, y: 0.04, width: 0.5, height: 0.015)),
      TextRecognizer.Region(
        text: "bottom", rect: CGRect(x: 0.2, y: 0.92, width: 0.5, height: 0.015)),
    ]
    var values = [String]()
    view.pickText(lines) { text, _ in
      values.append(text)
      return true
    }
    let picker = try XCTUnwrap(view.subviews.compactMap { $0 as? TextRegions }.first)
    picker.keyDown(with: try key(kVK_DownArrow))
    XCTAssertEqual(picker.selectedText, "top")
    picker.keyDown(with: try key(kVK_DownArrow))
    XCTAssertEqual(picker.selectedText, "bottom")
    XCTAssertTrue(picker.clipArea.contains(lines[1].frame(in: picker.area)))
    func scroll(_ pixels: Int32) throws {
      let wheel = try XCTUnwrap(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: pixels, wheel2: 0,
          wheel3: 0))
      picker.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
      view.layoutSubtreeIfNeeded()
    }
    try scroll(4000)
    XCTAssertEqual(picker.selectedText, "")
    picker.keyDown(with: try key(kVK_Return))
    XCTAssertTrue(values.isEmpty)
    try scroll(-4000)
    view.endPickingText()
    view.pickText(lines) { text, _ in
      values.append(text)
      return true
    }
    let reopened = try XCTUnwrap(view.subviews.compactMap { $0 as? TextRegions }.first)
    XCTAssertEqual(reopened.selectedText, "")
    reopened.keyDown(with: try key(kVK_DownArrow))
    XCTAssertEqual(reopened.selectedText, "bottom")
    reopened.keyDown(with: try key(kVK_Return))
    XCTAssertEqual(values, ["bottom"])
  }

  func testCompactActionsNeverDrawLabelsOverIcons() {
    _ = NSApplication.shared
    let lang = LanguageSettings.shared
    let original = lang.selection
    defer { lang.apply(original) }
    let bar = CaptureBar()
    for w in [340, 624, 714, 734, 1008, 1264] {
      bar.fit(width: CGFloat(w))
      for locale in [AppLanguage.chinese, .english] {
        lang.apply(locale)
        for b in bar.subviews.compactMap({ $0 as? NSButton }) where !b.isHidden {
          XCTAssertFalse(b.accessibilityLabel()?.isEmpty ?? true)
          if b.bounds.width <= 34 {
            XCTAssertEqual(b.imagePosition, .imageOnly, "\(w) \(b.title)")
          } else {
            XCTAssertLessThanOrEqual(
              b.intrinsicContentSize.width, b.bounds.width, "\(w) \(b.title)")
          }
        }
      }
    }
  }

  func testDraftCropsPixelsRebasesAnnotationsAndPreservesPrivacyAndUndo() throws {
    var frame = try testFrame(width: 480, height: 360)
    frame.canRecord = false
    var editor = Editor()
    editor.commit(try XCTUnwrap(Selection(CGRect(x: 0, y: 0, width: 450, height: 350))))
    var area = try XCTUnwrap(Selection(CGRect(x: 65, y: 50, width: 340, height: 240)))
    editor.commit(area)
    area.add(
      Annotation(
        tool: .rectangle, ink: .red, width: 2,
        points: [CGPoint(x: 100, y: 85), CGPoint(x: 155, y: 125)]))
    editor.commit(area)
    let draft = try CaptureDraft(frame: frame, editor: editor, scrollOffset: 0)
    XCTAssertFalse(draft.canRecord)
    XCTAssertEqual(draft.image.width, 340)
    XCTAssertEqual(draft.image.height, 240)
    var saved = draft.editor
    let region = try XCTUnwrap(saved.selection)
    XCTAssertEqual(region.rect.origin, .zero)
    XCTAssertEqual(
      try Renderer.png(frame.image, selection: area),
      try Renderer.png(draft.image, selection: region))
    saved.undo()
    XCTAssertFalse(saved.canUndo)
    XCTAssertTrue(saved.selection?.marks.isEmpty == true)
    saved.redo()
    XCTAssertEqual(saved.selection, region)
  }

  func testLongImageCopySkipsEditorAndWritesOnce() async throws {
    _ = NSApplication.shared
    let board = TestBoard()
    let prefs = Preferences(
      defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)),
      clipboard: Clipboard(board), store: HistoryStore(url: nil))
    defer { prefs.history.stop() }
    let session = CaptureController(
      settings: prefs, pins: PinBoard(clipboard: prefs.history.clipboard))
    let frame = try testFrame(width: 240, height: 1600)
    session.copyLongImage(frame, change: board.changeCount, revision: prefs.history.revision)
    XCTAssertNil(session.activeCanvas)
    await session.task?.value
    XCTAssertEqual(board.writes, 1)
    XCTAssertEqual(board.items.first?.data(forType: .png), try Renderer.encodePNG(frame.image))
    XCTAssertNil(session.activeCanvas)
    XCTAssertFalse(session.canRestoreDraft)
  }
}

extension InteractionTests {
  func testHistoryMouseTravelToRightPaneNeverChangesLockedTarget() async throws {
    _ = NSApplication.shared
    let board = TestBoard()
    let history = HistoryService(
      defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)),
      clipboard: Clipboard(board), store: HistoryStore(url: nil))
    defer { history.stop() }
    for width in [602, 601, 600] {
      try await history.store.record(sampleClip(kind: .capture, width: width))
    }
    let panel = HistoryWindow(history: history, pins: PinBoard(clipboard: history.clipboard))
    defer { panel.close() }
    let model = panel.model
    await model.load()
    panel.contentView?.layoutSubtreeIfNeeded()
    let first = try XCTUnwrap(model.results.first)
    let button = HistoryRowControl(id: first.id, action: .copy)
    try await waitUntil { model.rowFrames[button] != nil }
    model.preview(first.id)
    let start = try XCTUnwrap(model.rowFrames[button])
    for endX in [459.0, 540.0] {
      for step in 0...26 {
        let ratio = CGFloat(step) / 26
        let point = CGPoint(
          x: 110 + ratio * (endX - 110),
          y: panel.frame.height - (start.midY + ratio * (326 - start.midY)))
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: step, clickCount: 0,
            pressure: 0))
        panel.sendEvent(event)
        XCTAssertEqual(model.current?.id, first.id)
      }
    }
    XCTAssertEqual(board.writes, 0)
    model.imageText = { clip in "\(try clip.image().width)" }
    await model.act(.recognize, on: model.current)
    XCTAssertEqual(board.text, "600")
    XCTAssertEqual(board.writes, 1)
    XCTAssertFalse(panel.isVisible)
  }
}

extension InteractionTests {
  func testCancellingHistoryRecognitionKeepsSourceAndAllowsRetry() async throws {
    let board = TestBoard()
    let history = HistoryService(
      defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)),
      clipboard: Clipboard(board), store: HistoryStore(url: nil))
    defer { history.stop() }
    let model = HistoryModel(history: history, pins: PinBoard(clipboard: history.clipboard))
    defer { model.close() }
    try await history.store.record(sampleClip())
    await model.load()
    let row = try XCTUnwrap(model.current)
    var closes = 0
    model.dismiss = { closes += 1 }
    let started = expectation(description: "image text requested")
    var reply: CheckedContinuation<String, Never>?
    model.imageText = { _ in
      await withCheckedContinuation {
        reply = $0
        started.fulfill()
      }
    }
    let operation = model.submit(.recognize, on: row)
    await fulfillment(of: [started], timeout: 3)
    model.cancelReview()
    reply?.resume(returning: "stale")
    await operation.value
    XCTAssertEqual(closes, 0)
    XCTAssertEqual(board.writes, 0)
    XCTAssertNil(model.failure)
    XCTAssertEqual(model.current?.id, row.id)
    model.imageText = { _ in "requested" }
    await model.submit(.recognize, on: row).value
    XCTAssertEqual(board.writes, 1)
    XCTAssertEqual(board.text, "requested")
    XCTAssertEqual(closes, 1)
  }
}
