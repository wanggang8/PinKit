import AppKit
import Carbon.HIToolbox
import XCTest

@testable import PinKit

@MainActor final class CaptureGuideTests: XCTestCase {
  private func mouse(
    _ type: NSEvent.EventType, _ p: CGPoint, _ panel: CapturePanel, option: Bool = false
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: panel.canvas.convert(p, to: nil),
        modifierFlags: option ? .option : [], timestamp: 0, windowNumber: panel.windowNumber,
        context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1))
  }

  func testWindowOrDragAndOptionEdit() throws {
    var frame = try testFrame()
    let front = CGRect(x: 20, y: 20, width: 150, height: 80)
    frame.windows = [front, frame.display.bounds]
    for click in [true, false] {
      let panel = CapturePanel(frame: frame)
      defer { panel.close() }
      let view = panel.canvas
      let start = CGPoint(x: 35, y: 35)
      view.quickCopy = true
      view.mouseDown(with: try mouse(.leftMouseDown, start, panel))
      view.mouseUp(
        with: try mouse(.leftMouseUp, click ? start : CGPoint(x: 110, y: 110), panel, option: true))
      XCTAssertTrue(view.keepEditing)
      XCTAssertEqual(
        view.editor.selection?.rect, click ? front : CGRect(x: 35, y: 35, width: 75, height: 75))
    }
    let region = LastArea(display: frame.display, size: frame.pixelSize, rect: front)
    XCTAssertNil(region.selection(in: try testFrame(width: 777)))
    XCTAssertEqual(region.selection(in: frame)?.rect, front)
    XCTAssertEqual(
      FrozenDisplay.regions(
        [CGRect(x: -110, y: 10, width: 80, height: 60)],
        screen: CGRect(x: -100, y: 0, width: 100, height: 100),
        pixels: CGSize(width: 200, height: 200)),
      [CGRect(x: 0, y: 20, width: 140, height: 120)])
  }

  func testPickExactRetinaPixelWithKeyboard() throws {
    let display = Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 320, height: 200), scale: 2)
    let panel = CapturePanel(frame: FrozenDisplay(display: display, image: try testFrame().image))
    defer { panel.close() }
    let view = panel.canvas
    view.purpose = .color
    var copied: String?
    view.onColor = { copied = $0 }
    view.mouseMoved(with: try mouse(.mouseMoved, CGPoint(x: 160, y: 40), panel))
    for key in [kVK_LeftArrow, kVK_Return] {
      view.keyDown(
        with: try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key))))
    }
    XCTAssertEqual(copied, "#FF0000")
    XCTAssertEqual(ColorFormat.rgb.string(red: 12, green: 2, blue: 80), "rgb(12, 2, 80)")
    XCTAssertEqual(ColorFormat.hsl.string(red: 0, green: 0, blue: 255), "hsl(240, 100%, 50%)")
    XCTAssertEqual(ColorFormat.hsl.string(red: 0, green: 0, blue: 0), "hsl(0, 0%, 0%)")
  }

  func testQuickSaveNeverReplacesAnotherImage() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let date = Date()
    let a = try await ImageOutput.quickSave(Data([1]), to: folder, date: date)
    let b = try await ImageOutput.quickSave(Data([2]), to: folder, date: date)
    XCTAssertNotEqual(a, b)
    XCTAssertEqual(try Data(contentsOf: a), Data([1]))
    XCTAssertEqual(try Data(contentsOf: b), Data([2]))
  }

  func testExcludedPinTextStaysPrivateAfterCleanupAndRecopy() async throws {
    let board = TestBoard()
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let settings = Preferences(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    let history = settings.history
    history.policy = HistoryPolicy(copies: true)
    let controller = CaptureController(
      settings: settings, pins: PinBoard(clipboard: history.clipboard))
    defer {
      controller.finish()
      controller.notice.dismiss()
      history.stop()
      defaults.removePersistentDomain(forName: id)
    }
    let tools = TextTools(history.clipboard)
    tools.editingJSON = false
    controller.onResult = { tools.receiveOCR($0, canRecord: $1) }
    controller.recognizeClip = { _ in "private\ntext" }
    var clip = try sampleClip()
    clip.canRecord = false
    controller.recognizeImage(clip)
    await controller.recognition?.value
    XCTAssertEqual(board.text, "private\ntext")
    XCTAssertFalse(Clipboard.allowed(try XCTUnwrap(board.items.first), excluding: []))
    tools.mergeLines()
    let copied = await tools.apply(format: false, copy: true)
    XCTAssertTrue(copied)
    XCTAssertEqual(board.text, "private text")
    XCTAssertFalse(Clipboard.allowed(try XCTUnwrap(board.items.first), excluding: []))
    await history.flush()
    let rows = try await history.store.list()
    XCTAssertTrue(rows.isEmpty)
  }
}

extension CaptureGuideTests {
  func testNewImageCancelsOldRecognitionAndEarlierClipboardWins() async throws {
    let board = TestBoard()
    let key = UUID().uuidString
    let prefs = Preferences(
      defaults: UserDefaults(suiteName: key)!, clipboard: Clipboard(board),
      store: HistoryStore(url: nil))
    let session = CaptureController(
      settings: prefs, pins: PinBoard(clipboard: prefs.history.clipboard))
    defer {
      session.finish()
      session.notice.dismiss()
      prefs.history.stop()
      UserDefaults.standard.removePersistentDomain(forName: key)
    }
    let first = try sampleClip(width: 320)
    let second = try sampleClip(width: 640)
    let started = expectation(description: "first request entered")
    var resume: CheckedContinuation<String, Never>?
    session.recognizeClip = { clip in
      if clip == first {
        return await withCheckedContinuation {
          resume = $0
          started.fulfill()
        }
      }
      return "second"
    }
    session.recognizeImage(first)
    let old = try XCTUnwrap(session.recognition)
    await fulfillment(of: [started], timeout: 2)
    session.recognizeImage(second)
    let next = try XCTUnwrap(session.recognition)
    resume?.resume(returning: "first")
    await old.value
    await next.value
    XCTAssertEqual(board.text, "second")
    XCTAssertEqual(board.writes, 1)
    let change = board.changeCount
    board.external("more recent")
    session.recognizeImage(second, initialCount: change)
    await session.recognition?.value
    XCTAssertEqual(board.text, "more recent")
    XCTAssertEqual(board.writes, 1)
  }
}

extension CaptureGuideTests {
  func testKeyboardSelectsWindowAndFocusReturnsFromToolbar() throws {
    var frame = try testFrame()
    frame.windows = [
      CGRect(x: 20, y: 20, width: 300, height: 200),
      CGRect(x: 100, y: 80, width: 420, height: 290),
    ]
    let panel = CapturePanel(frame: frame)
    defer { panel.close() }
    let view = panel.canvas
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(view)
    func key(_ code: Int, flags: NSEvent.ModifierFlags = []) throws {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero,
          modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
          characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
      (panel.firstResponder as? NSView)?.keyDown(with: event)
    }
    try key(kVK_Tab, flags: .shift)
    XCTAssertNil(view.editor.selection)
    XCTAssertTrue((view.accessibilityValue() as? String)?.contains("420 × 290") == true)
    try key(kVK_Return, flags: .option)
    XCTAssertEqual(view.editor.selection?.rect, frame.windows.last)
    XCTAssertTrue(view.keepEditing)
    view.layoutSubtreeIfNeeded()
    try key(kVK_Tab)
    let bar = try XCTUnwrap(panel.firstResponder as? CaptureBar)
    XCTAssertEqual(bar.accessibilityRole(), .toolbar)
    for button in bar.subviews.compactMap({ $0 as? NSButton }) {
      XCTAssertFalse(button.accessibilityLabel()?.isEmpty ?? true)
    }
    try key(kVK_Tab, flags: .shift)
    let copy = try XCTUnwrap(panel.firstResponder as? NSButton)
    XCTAssertEqual(copy.title, tr("复制图片"))
    try key(kVK_Tab)
    XCTAssertTrue(panel.firstResponder === bar)
    for button in bar.subviews.compactMap({ $0 as? NSButton }).filter({
      $0.isEnabled && !$0.isHidden
    }) {
      try key(kVK_Tab)
      XCTAssertTrue(panel.firstResponder === button)
    }
    try key(kVK_Escape)
    XCTAssertTrue(panel.firstResponder === view)
    view.purpose = .color
    try key(kVK_RightArrow)
    XCTAssertTrue((view.accessibilityValue() as? String)?.hasPrefix("#") == true)
  }
}

extension CaptureGuideTests {
  func testPagingLongImageKeepsSelectionAndToolbarFixed() throws {
    let display = Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 820, height: 520), scale: 1)
    let image = try testFrame(width: 640, height: 2400).image
    let panel = CapturePanel(frame: FrozenDisplay(display: display, image: image))
    defer { panel.close() }
    let canvas = panel.canvas
    canvas.selectLongImage()
    canvas.layoutSubtreeIfNeeded()
    let selection = try XCTUnwrap(canvas.editor.selection)
    let bar = canvas.toolbar.frame
    let top = try XCTUnwrap(canvas.selectionInScreen).minY
    func page(_ code: Int) throws -> CGFloat {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: 0,
          windowNumber: panel.windowNumber, context: nil, characters: "",
          charactersIgnoringModifiers: "",
          isARepeat: false, keyCode: UInt16(code)))
      canvas.keyDown(with: event)
      canvas.layoutSubtreeIfNeeded()
      XCTAssertEqual(canvas.editor.selection, selection)
      XCTAssertEqual(canvas.toolbar.frame, bar)
      return try XCTUnwrap(canvas.selectionInScreen).minY
    }
    let second = try page(kVK_PageDown)
    XCTAssertGreaterThan(second, top)
    XCTAssertEqual(try page(kVK_PageUp), top, accuracy: 0.5)
    let end = try page(kVK_End)
    XCTAssertGreaterThan(end, second)
    XCTAssertEqual(try page(kVK_PageDown), end)
    XCTAssertEqual(try page(kVK_Home), top)
    XCTAssertEqual(try page(kVK_PageUp), top)
  }
}
