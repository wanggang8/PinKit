import AppKit
import Carbon.HIToolbox
import XCTest

@testable import PinKit

@MainActor
final class WindowTests: XCTestCase {
  private func move(_ type: NSEvent.EventType, _ p: CGPoint, in view: CaptureView) throws {
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: view.convert(p, to: nil),
        modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1))
    switch type {
    case .leftMouseDown: view.mouseDown(with: event)
    case .leftMouseDragged: view.mouseDragged(with: event)
    case .leftMouseUp: view.mouseUp(with: event)
    default: XCTFail("Unexpected event")
    }
  }

  private func attach(_ view: NSView, name: String) throws {
    view.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testSelectionAndCommandDispatch() throws {
    let panel = try CapturePanel(frame: testFrame(width: 860, height: 530))
    defer { panel.close() }
    let view = panel.canvas
    var selected = 0
    view.onSelection = { selected += 1 }
    try move(.leftMouseDown, .init(x: 50, y: 60), in: view)
    try move(.leftMouseDragged, .init(x: 750, y: 395), in: view)
    try move(.leftMouseUp, .init(x: 750, y: 395), in: view)
    XCTAssertEqual(selected, 1)
    let rect = CGRect(x: 50, y: 60, width: 700, height: 335)
    XCTAssertEqual(view.editor.selection?.rect, rect)
    try attach(view, name: "Editor")
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    XCTAssertTrue(view.bounds.contains(view.toolbar.frame))
    XCTAssertFalse(view.toolbar.isHidden)
    let buttons = bar.subviews.compactMap { $0 as? NSButton }
    XCTAssertTrue(buttons.allSatisfy { $0.image != nil })
    let arrow = try XCTUnwrap(buttons.first { $0.toolTip == "箭头" })
    XCTAssertTrue(arrow.isHidden)
    try XCTUnwrap(buttons.first { $0.toolTip == "标注" }).performClick(nil)
    XCTAssertFalse(arrow.isHidden)
    arrow.performClick(nil)
    try move(.leftMouseDown, .init(x: 125, y: 140), in: view)
    try move(.leftMouseUp, .init(x: 304, y: 321), in: view)
    XCTAssertEqual(view.editor.selection?.marks.first?.tool, .arrow)
    view.toggleTools()
    view.layoutSubtreeIfNeeded()
    XCTAssertTrue(view.toolbar.isHidden)
    view.toggleTools()
    var output: Selection?
    view.onOutput = { selection, _ in output = selection }
    view.output(.copy)
    XCTAssertEqual(output, view.editor.selection)
    var cancelled = false
    view.onCancel = { cancelled = true }
    view.cancelOperation(nil)
    XCTAssertTrue(cancelled)
  }

  func testSettingsDefaultsAndAppearance() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = Preferences(defaults: defaults)
    settings.registerShortcuts()
    defer { settings.shortcut.stop() }
    XCTAssertEqual(settings.bindings[.capture]?.label, "⇧⌘2")
    XCTAssertEqual(settings.bindings[.history]?.label, "⇧⌘1")
    XCTAssertFalse(settings.quick)
    settings.quick = true
    XCTAssertTrue(Preferences(defaults: defaults).quick)
    let window = SettingsWindow(settings)
    defer { window.close() }
    let view = try XCTUnwrap(window.contentView)
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      window.appearance = NSAppearance(named: name)
      try attach(view, name: "Settings-" + name.rawValue)
    }
  }
}

extension WindowTests {
  func testCompactToolbar() throws {
    _ = NSApplication.shared
    let bar = CaptureBar()
    for width in [900, 340, 425, 720] {
      bar.fit(width: CGFloat(width))
      XCTAssertLessThanOrEqual(bar.frame.width, CGFloat(width))
      let buttons = bar.subviews.compactMap { $0 as? NSButton }
      let markup = try XCTUnwrap(buttons.first { $0.toolTip == tr("标注") })
      for expanded in [false, true] {
        XCTAssertLessThanOrEqual(bar.frame.width, CGFloat(width))
        let visible = buttons.filter { !$0.isHidden }
        XCTAssertEqual(visible.contains { $0.toolTip == tr("矩形") }, expanded)
        XCTAssertEqual(visible.contains { $0.toolTip == tr("箭头") }, expanded)
        if !expanded { XCTAssertEqual(visible.count, 7) }
        XCTAssertTrue(visible.contains { $0.toolTip == tr("复制图片 ⌘C") })
        for button in visible {
          XCTAssertTrue(bar.bounds.contains(button.frame))
          XCTAssertFalse(visible.contains { $0 !== button && $0.frame.intersects(button.frame) })
        }
        markup.performClick(nil)
      }
    }
  }

  func testWindowAndFrameAreReleased() throws {
    weak var canvas: CaptureView?
    weak var window: CapturePanel?
    try autoreleasepool {
      let panel = try CapturePanel(frame: testFrame())
      canvas = panel.canvas
      window = panel
      panel.close()
    }
    XCTAssertNil(window)
    XCTAssertNil(canvas)
  }

  func testTextAndUndoFromWindow() throws {
    let panel = try CapturePanel(frame: testFrame())
    defer { panel.close() }
    let view = panel.canvas
    try move(.leftMouseDown, .init(x: 20, y: 40), in: view)
    try move(.leftMouseUp, .init(x: 505, y: 290), in: view)
    view.layoutSubtreeIfNeeded()
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.text))
    try move(.leftMouseDown, .init(x: 472, y: 240), in: view)
    let field = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
    field.stringValue = "测试：右边缘"
    XCTAssertTrue(view.hasEdits)
    XCTAssertTrue(
      view.control(
        field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertEqual(view.editor.selection?.marks.first?.text, "测试：右边缘")
    bar.send(.undo)
    XCTAssertTrue(view.editor.selection?.marks.isEmpty == true)
    bar.send(.redo)
    XCTAssertEqual(view.editor.selection?.marks.count, 1)
    try attach(view, name: "Text")
  }
}

extension WindowTests {
  func testKeyEquivalentsAndCancelledDrag() throws {
    let panel = try CapturePanel(frame: testFrame())
    defer { panel.close() }
    let view = panel.canvas
    panel.makeFirstResponder(view)
    func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = [.command]) throws {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags,
          timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: text,
          charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
      XCTAssertTrue(panel.performKeyEquivalent(with: event))
    }
    try move(.leftMouseDown, .init(x: 10, y: 10), in: view)
    try move(.leftMouseUp, .init(x: 350, y: 160), in: view)
    let first = view.editor.selection
    try move(.leftMouseDown, .init(x: 405, y: 180), in: view)
    try move(.leftMouseDragged, .init(x: 580, y: 300), in: view)
    view.cancelOperation(nil)
    try move(.leftMouseUp, .init(x: 580, y: 300), in: view)
    XCTAssertEqual(view.editor.selection, first)
    try move(.leftMouseDown, .init(x: 405, y: 180), in: view)
    try move(.leftMouseUp, .init(x: 580, y: 300), in: view)
    let second = view.editor.selection
    try key(6, "z")
    XCTAssertEqual(view.editor.selection, first)
    try key(6, "Z", [.command, .shift])
    XCTAssertEqual(view.editor.selection, second)
    var requests: [CaptureController.Destination] = []
    view.onOutput = { selection, destination in
      XCTAssertEqual(selection, second)
      requests.append(destination)
    }
    try key(1, "s")
    try key(8, "c")
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.pin)
    XCTAssertEqual(requests, [.save, .copy, .pin])
  }

  func testWritingPNGAndInvalidDestination() async throws {
    let frame = try testFrame()
    let selection = try XCTUnwrap(Selection(CGRect(x: 4, y: 9, width: 52, height: 100)))
    let bytes = try Renderer.png(frame.image, selection: selection)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".png")
    try await ImageOutput.write(bytes, to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    do {
      try await ImageOutput.write(bytes, to: file.appendingPathComponent("bad.png"))
      XCTFail("Expected invalid destination")
    } catch {
      XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
  }
}

extension WindowTests {
  func testMenuBarAndSettingsCommand() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let delegate = AppDelegate()
    let prefs = Preferences(defaults: defaults)
    prefs.update(nil, for: .capture)
    prefs.update(nil, for: .history)
    delegate.configure(preferences: prefs)
    defer {
      delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }
    let status = try XCTUnwrap(delegate.status)
    XCTAssertTrue(status.isVisible)
    XCTAssertNotNil(status.button?.image)
    let menu = try XCTUnwrap(status.menu)
    delegate.menuNeedsUpdate(menu)
    let titles = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map(\.title)
    XCTAssertEqual(
      titles,
      ["区域截图", "滚动截图", "贴图", "历史", "框选识字", "屏幕取色", "编辑 JSON", "语言 / Language", "设置…", "退出拾屏"])
    let index = try XCTUnwrap(menu.items.firstIndex(where: { $0.title == "设置…" }))
    menu.performActionForItem(at: index)
    let window = try XCTUnwrap(NSApp.windows.first { $0 is SettingsWindow && $0.isVisible })
    XCTAssertEqual(window.title, "拾屏设置")
    window.close()
    XCTAssertFalse(window.isVisible)
    XCTAssertFalse(NSApp.windows.contains { $0 is CapturePanel && $0.isVisible })
  }
}

extension WindowTests {
  func testPinSelectionAndHistoryDuringEditing() async throws {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let pasteboard = NSPasteboard.withUniqueName()
    let clipboard = Clipboard(pasteboard)
    let preferences = Preferences(
      defaults: defaults, clipboard: clipboard, store: HistoryStore(url: nil))
    let pins = PinBoard(clipboard: clipboard)
    let session = CaptureController(settings: preferences, pins: pins)
    let service = preferences.history
    service.policy.captures = true
    defer {
      session.finish()
      for pin in pins.windows { pin.close() }
      service.stop()
      pasteboard.releaseGlobally()
      defaults.removePersistentDomain(forName: id)
    }
    try clipboard.copy(.text("untouched"))
    let source = try testFrame(width: 700, height: 500)
    session.present([source], purpose: .capture)
    let panel = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible })
    let view = panel.canvas
    try move(.leftMouseDown, .init(x: 55, y: 65), in: view)
    try move(.leftMouseUp, .init(x: 550, y: 465), in: view)
    let first = try XCTUnwrap(view.editor.selection)
    let expected = try Renderer.png(source.image, selection: first)
    session.pin()
    await session.task?.value
    await service.flush()
    XCTAssertNil(session.activeCanvas)
    XCTAssertEqual(pins.windows.first?.clip.data, expected)
    XCTAssertEqual(pasteboard.string(forType: .string), "untouched")
    session.present([source], purpose: .capture)
    let second = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible })
    try move(.leftMouseDown, .init(x: 60, y: 70), in: second.canvas)
    try move(.leftMouseUp, .init(x: 510, y: 460), in: second.canvas)
    let state = second.canvas.editor.selection
    let history = HistoryModel(history: service, pins: pins)
    await history.load()
    await history.act(.pin, on: history.current)
    XCTAssertEqual(pins.windows.count, 2)
    XCTAssertEqual(pasteboard.string(forType: .string), "untouched")
    session.toggleTools()
    XCTAssertTrue(pins.hidden)
    session.toggleTools()
    XCTAssertFalse(pins.hidden)
    pins.windows.last?.close()
    XCTAssertEqual(session.activeCanvas?.editor.selection, state)
    second.canvas.recognizeSelection()
    session.cancelRecognition()
    try clipboard.copy(.text("later"))
    await Task.yield()
    XCTAssertEqual(pasteboard.string(forType: .string), "later")
    XCTAssertFalse(second.canvas.busy)
    XCTAssertEqual(second.canvas.editor.selection, state)
    session.start(.color)
    XCTAssertTrue(pins.hidden)
    second.canvas.cancelOperation(nil)
    XCTAssertFalse(pins.hidden)
    XCTAssertEqual(pasteboard.string(forType: .string), "later")
    session.start(.color)
    try move(.leftMouseDown, .init(x: 96, y: 155), in: second.canvas)
    XCTAssertFalse(pins.hidden)
    XCTAssertEqual(pasteboard.string(forType: .string), "#FF0000")
    XCTAssertNil(session.activeCanvas)
    XCTAssertEqual(second.canvas.editor.selection, state)
  }
}

extension WindowTests {
  func testLateRecognitionPreservesNewCopyAndDraft() async throws {
    let image = try ToolTests.recognitionCard()
    let frame = FrozenDisplay(display: try testFrame(width: 780, height: 180).display, image: image)
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let board = NSPasteboard.withUniqueName()
    let clipboard = Clipboard(board)
    let settings = Preferences(
      defaults: defaults, clipboard: clipboard, store: HistoryStore(url: nil))
    let session = CaptureController(settings: settings, pins: PinBoard(clipboard: clipboard))
    defer {
      session.finish()
      session.notice.dismiss()
      settings.history.stop()
      defaults.removePersistentDomain(forName: id)
      board.releaseGlobally()
    }
    var draft = "之前的结果"
    session.onResult = { text, _ in draft = text }
    session.present([frame], purpose: .capture)
    let view = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible }?.canvas)
    try move(.leftMouseDown, CGPoint(x: 1, y: 1), in: view)
    try move(.leftMouseUp, CGPoint(x: 779, y: 179), in: view)
    let selection = view.editor.selection
    view.recognizeSelection()
    let pending = try XCTUnwrap(session.recognition)
    try clipboard.copy(.text("刚复制的内容"))
    await pending.value
    XCTAssertEqual(board.string(forType: .string), "刚复制的内容")
    XCTAssertEqual(draft, "之前的结果")
    XCTAssertNotNil(session.pendingResult)
    session.notice.dismiss()
    session.takePendingResult()
    XCTAssertTrue(draft.contains("2026"))
    XCTAssertNil(session.pendingResult)
    XCTAssertEqual(board.string(forType: .string), "刚复制的内容")
    XCTAssertFalse(view.busy)
    XCTAssertEqual(view.editor.selection, selection)
    settings.history.policy.copies = true
    session.start(.ocr)
    await session.recognition?.value
    XCTAssertTrue(draft.contains("2026"))
    XCTAssertEqual(board.string(forType: .string), draft)
    await settings.history.flush()
    let rows = try await settings.history.store.list()
    XCTAssertEqual(rows.map(\.title), [draft])
    XCTAssertEqual(view.editor.selection, selection)
    XCTAssertNil(session.activeCanvas)
    session.notice.dismiss()
    session.present([frame], purpose: .capture)
    let reopened = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible }?.canvas)
    reopened.restoreRegion(try XCTUnwrap(selection))
    reopened.recognizeSelection()
    let cancelled = try XCTUnwrap(session.recognition)
    session.finish()
    draft = "更新后的草稿"
    try clipboard.copy(.text("关闭后复制"))
    await cancelled.value
    await settings.history.flush()
    XCTAssertEqual(draft, "更新后的草稿")
    XCTAssertEqual(board.string(forType: .string), "关闭后复制")
    XCTAssertNil(session.notice.panel)
    XCTAssertNil(session.activeCanvas)
  }

  func testClearWhileEncodingNeverRepopulatesHistory() async throws {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let board = NSPasteboard.withUniqueName()
    let clipboard = Clipboard(board)
    let settings = Preferences(
      defaults: defaults, clipboard: clipboard, store: HistoryStore(url: nil))
    let session = CaptureController(settings: settings, pins: PinBoard(clipboard: clipboard))
    defer {
      session.finish()
      settings.history.stop()
      defaults.removePersistentDomain(forName: id)
      board.releaseGlobally()
    }
    settings.history.policy.captures = true
    settings.quick = true
    session.present([try testFrame()], purpose: .capture)
    let view = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible }?.canvas)
    try move(.leftMouseDown, .init(x: 30, y: 30), in: view)
    try move(.leftMouseUp, .init(x: 550, y: 300), in: view)
    let pending = try XCTUnwrap(session.task)
    await settings.history.clear()
    await pending.value
    await settings.history.flush()
    XCTAssertNotNil(board.data(forType: .png))
    let rows = try await settings.history.store.list()
    XCTAssertTrue(rows.isEmpty)
  }
}

extension WindowTests {
  func testToolbarDragUsesVisibleOriginAndReset() throws {
    let panel = try CapturePanel(frame: testFrame(width: 900, height: 550))
    defer { panel.close() }
    let view = panel.canvas
    try move(.leftMouseDown, .init(x: 40, y: 40), in: view)
    try move(.leftMouseUp, .init(x: 790, y: 295), in: view)
    view.layoutSubtreeIfNeeded()
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    let initial = view.toolbar.frame.origin
    let selection = view.editor.selection
    func event(_ type: NSEvent.EventType, dx: CGFloat = 0, dy: CGFloat = 0) throws -> NSEvent {
      let origin = bar.convert(CGPoint(x: 14, y: 22), to: nil)
      return try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: CGPoint(x: origin.x + dx, y: origin.y + dy), modifierFlags: [],
          timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
          clickCount: 1, pressure: 1))
    }
    bar.mouseDown(with: try event(.leftMouseDown))
    bar.mouseDragged(with: try event(.leftMouseDragged, dx: 12, dy: 22))
    bar.mouseUp(with: try event(.leftMouseUp, dx: 12, dy: 22))
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(view.toolbar.frame.origin, CGPoint(x: initial.x + 12, y: initial.y - 22))
    bar.mouseDown(with: try event(.leftMouseDown))
    bar.mouseUp(with: try event(.leftMouseUp))
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(view.toolbar.frame.origin, initial)
    XCTAssertTrue(panel.makeFirstResponder(bar))
    func key(_ code: Int) throws {
      bar.keyDown(
        with: try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))))
      view.layoutSubtreeIfNeeded()
    }
    try key(kVK_UpArrow)
    XCTAssertEqual(view.toolbar.frame.minY, initial.y - 1)
    try key(kVK_Space)
    XCTAssertEqual(view.toolbar.frame.origin, initial)
    try key(kVK_Escape)
    XCTAssertTrue(panel.firstResponder === view)
    XCTAssertEqual(view.editor.selection, selection)
  }

  func testQuickCopyOnEachConnectedDisplay() async throws {
    let screens = Display.connected
    XCTAssertFalse(screens.isEmpty)
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let board = NSPasteboard.withUniqueName()
    let clipboard = Clipboard(board)
    let settings = Preferences(
      defaults: defaults, clipboard: clipboard, store: HistoryStore(url: nil))
    let session = CaptureController(settings: settings, pins: PinBoard(clipboard: clipboard))
    defer {
      session.finish()
      settings.history.stop()
      defaults.removePersistentDomain(forName: id)
      board.releaseGlobally()
    }
    settings.quick = true
    let frames = try screens.map { screen in
      let rect = CGRect(
        x: screen.bounds.midX - 200, y: screen.bounds.midY - 150, width: 400, height: 300)
      let image = try testFrame(width: Int(400 * screen.scale), height: Int(300 * screen.scale))
        .image
      return FrozenDisplay(
        display: Display(id: screen.id, bounds: rect, scale: screen.scale), image: image)
    }
    for source in frames {
      board.clearContents()
      session.present(frames, purpose: .capture)
      let panels = NSApp.windows.compactMap { $0 as? CapturePanel }.filter(\.isVisible)
      XCTAssertEqual(panels.count, frames.count)
      let panel = try XCTUnwrap(
        panels.first { $0.canvas.frameImage.display.id == source.display.id })
      XCTAssertEqual(panel.frame.origin, source.display.bounds.origin)
      let view = panel.canvas
      try move(.leftMouseDown, .init(x: 290, y: 200), in: view)
      try move(.leftMouseDragged, .init(x: 70, y: 60), in: view)
      try move(.leftMouseUp, .init(x: 70, y: 60), in: view)
      XCTAssertEqual(panels.filter(\.isVisible).count, 1)
      let expected = CGRect(x: 70, y: 60, width: 220, height: 140).applying(
        CGAffineTransform(scaleX: source.display.scale, y: source.display.scale))
      XCTAssertEqual(view.editor.selection?.rect, expected)
      await session.task?.value
      XCTAssertFalse(panels.contains(where: \.isVisible))
      XCTAssertEqual(
        board.data(forType: .png),
        try Renderer.png(source.image, selection: XCTUnwrap(Selection(expected))))
      print("Verified display", source.display.bounds.origin, source.display.scale, expected)
    }
  }
}

extension WindowTests {
  func testDragDirectionsPanAndRestoreClippedMarks() throws {
    let source = try testFrame()
    let rect = CGRect(x: 90, y: 60, width: 410, height: 240)
    for (a, b) in [(Handle.nw, Handle.se), (.ne, .sw), (.sw, .ne), (.se, .nw)] {
      let panel = CapturePanel(frame: source)
      defer { panel.close() }
      let view = panel.canvas
      func drag(_ start: CGPoint, _ end: CGPoint) throws {
        try move(.leftMouseDown, start, in: view)
        try move(.leftMouseDragged, end, in: view)
        try move(.leftMouseUp, end, in: view)
      }
      func press(_ code: Int, shift: Bool = false, up: Bool = false) throws {
        let event = try XCTUnwrap(
          NSEvent.keyEvent(
            with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
        if up { view.keyUp(with: event) } else { view.keyDown(with: event) }
      }
      try drag(a.point(in: rect), b.point(in: rect))
      XCTAssertEqual(view.editor.selection?.rect, rect)
      try drag(.init(x: 12, y: 10), .init(x: 15, y: 21))
      XCTAssertEqual(view.editor.selection?.rect, rect)
      let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
      bar.send(.tool(.rectangle))
      try drag(.init(x: 300, y: 120), .init(x: 475, y: 245))
      let original = try XCTUnwrap(view.editor.selection)
      XCTAssertEqual(original.marks.count, 1)
      let expected = try Renderer.png(source.image, selection: original)
      try drag(Handle.e.point(in: rect), .init(x: 260, y: 180))
      XCTAssertEqual(view.editor.selection?.rect.maxX, 260)
      try drag(.init(x: 260, y: 180), Handle.e.point(in: rect))
      XCTAssertEqual(
        try Renderer.png(source.image, selection: XCTUnwrap(view.editor.selection)), expected)
      try press(kVK_Space)
      try drag(.init(x: 180, y: 130), .init(x: 200, y: 142))
      try press(kVK_Space, up: true)
      try press(kVK_RightArrow)
      try press(kVK_DownArrow, shift: true)
      let moved = try XCTUnwrap(view.editor.selection)
      XCTAssertEqual(moved.rect, CGRect(x: 111, y: 72, width: 410, height: 241))
      XCTAssertEqual(moved.marks.first?.offset, CGPoint(x: 21, y: 12))
      try drag(Handle.se.point(in: moved.rect), .init(x: 900, y: 800))
      let clipped = try XCTUnwrap(view.editor.selection)
      XCTAssertEqual(clipped.rect.maxX, 640)
      XCTAssertEqual(clipped.rect.maxY, 400)
      let png = try Renderer.png(source.image, selection: clipped)
      let decoded = try XCTUnwrap(NSBitmapImageRep(data: png))
      XCTAssertEqual(decoded.pixelsWide, Int(clipped.rect.width))
      XCTAssertEqual(decoded.pixelsHigh, Int(clipped.rect.height))
    }
  }
}

extension WindowTests {
  func testCompositionMustFinishBeforeCommitAndEscape() throws {
    let panel = try CapturePanel(frame: testFrame(width: 800, height: 500))
    defer { panel.close() }
    NSApp.activate(ignoringOtherApps: true)
    panel.makeKeyAndOrderFront(nil)
    let view = panel.canvas
    var outputs = 0
    view.onOutput = { _, _ in outputs += 1 }
    try move(.leftMouseDown, .init(x: 20, y: 15), in: view)
    try move(.leftMouseUp, .init(x: 650, y: 350), in: view)
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.text))
    for (i, word) in ["改成蓝色", "改成红色 e\u{301} 👩🏽‍💻"].enumerated() {
      try move(.leftMouseDown, .init(x: 627, y: 325 - CGFloat(i * 35)), in: view)
      let field = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
      XCTAssertNotEqual(field.focusRingType, .none)
      let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
      editor.setMarkedText(
        "gai", selectedRange: NSRange(location: 3, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertTrue(editor.hasMarkedText())
      for command in [
        #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)),
      ] {
        XCTAssertFalse(view.control(field, textView: editor, doCommandBy: command))
        XCTAssertTrue(field.superview === view)
        XCTAssertEqual(view.editor.selection?.marks.count, i)
      }
      editor.insertText(word, replacementRange: editor.markedRange())
      XCTAssertFalse(editor.hasMarkedText())
      XCTAssertTrue(
        view.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
      )
      XCTAssertEqual(view.editor.selection?.marks.last?.text, word)
      XCTAssertEqual(outputs, 0)
    }
    XCTAssertEqual(view.editor.selection?.marks.count, 2)
  }

  func testMenuOCRClosesMarkedCanvasAndKeepsRecoverableDraft() async throws {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let board = TestBoard()
    let prefs = Preferences(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    let app = AppDelegate()
    app.configure(preferences: prefs)
    let session = try XCTUnwrap(app.session)
    defer {
      session.finish()
      session.notice.dismiss()
      app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
      defaults.removePersistentDomain(forName: id)
    }
    let screen = try XCTUnwrap(
      NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)
    let bounds = CGRect(
      x: screen.visibleFrame.midX - 390, y: screen.visibleFrame.maxY - 180, width: 780, height: 180)
    let frame = FrozenDisplay(
      display: Display(id: 1, bounds: bounds, scale: 1), image: try ToolTests.recognitionCard())
    session.present([frame], purpose: .capture)
    let panel = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible })
    let view = panel.canvas
    try move(.leftMouseDown, .init(x: 2, y: 2), in: view)
    try move(.leftMouseUp, .init(x: 778, y: 178), in: view)
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.arrow))
    try move(.leftMouseDown, CGPoint(x: 65, y: 40), in: view)
    try move(.leftMouseDragged, CGPoint(x: 95, y: 68), in: view)
    try move(.leftMouseUp, CGPoint(x: 95, y: 68), in: view)
    XCTAssertTrue(view.hasEdits)
    bar.move(CGPoint(x: 60, y: 16))
    view.layoutSubtreeIfNeeded()
    let before = view.editor.selection
    let menu = try XCTUnwrap(app.status.menu)
    app.menuNeedsUpdate(menu)
    let index = try XCTUnwrap(menu.items.firstIndex { $0.title == "复制文字" })
    menu.performActionForItem(at: index)
    let pending = try XCTUnwrap(session.recognition)
    await pending.value
    XCTAssertFalse(panel.isVisible)
    XCTAssertNil(session.activeCanvas)
    XCTAssertTrue(session.canRestoreDraft)
    XCTAssertTrue(screen.visibleFrame.contains(try XCTUnwrap(session.notice.panel).frame))
    app.menuNeedsUpdate(menu)
    let resume = try XCTUnwrap(menu.items.firstIndex { $0.title == tr("继续编辑截图") && !$0.isHidden })
    menu.performActionForItem(at: resume)
    XCTAssertEqual(session.activeCanvas?.editor.selection?.marks.count, before?.marks.count)
    XCTAssertNil(session.draft)
    XCTAssertEqual(board.writes, 1)
    XCTAssertTrue(board.text?.contains("2026") == true)
  }
}

extension WindowTests {
  func testOverflowKeepsEditableAnnotationAndCompositionBlocksExport() async throws {
    let panel = try CapturePanel(frame: testFrame())
    defer { panel.close() }
    panel.makeKeyAndOrderFront(nil)
    let view = panel.canvas
    try move(.leftMouseDown, .init(x: 45, y: 50), in: view)
    try move(.leftMouseUp, .init(x: 190, y: 130), in: view)
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.text))
    try move(.leftMouseDown, .init(x: 163, y: 102), in: view)
    let field = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    var delivered = false
    view.onOutput = { _, _ in delivered = true }
    view.onOCR = { _ in delivered = true }
    editor.setMarkedText(
      "gai", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    view.output(.pin)
    view.recognizeSelection()
    XCTAssertFalse(delivered)
    XCTAssertTrue(editor.hasMarkedText())
    let text = String(repeating: "保留草稿", count: 60)
    editor.insertText(text, replacementRange: editor.markedRange())
    XCTAssertTrue(
      view.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertNil(NSApp.modalWindow)
    XCTAssertTrue(field.currentEditor() === editor)
    XCTAssertEqual(field.accessibilityHelp(), tr("请缩短文字，或取消输入后扩大选区。"))
    if #available(macOS 14.4, *) { try await attach(panel, "Annotation-Fit") }
    XCTAssertTrue(field.superview === view)
    XCTAssertEqual(field.stringValue, text)
    XCTAssertTrue(view.editor.selection?.marks.isEmpty == true)
    editor.insertText(
      "改成蓝色", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    XCTAssertNil(field.accessibilityHelp())
    XCTAssertTrue(
      view.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertEqual(view.editor.selection?.marks.last?.text, "改成蓝色")
    XCTAssertTrue(panel.firstResponder === view)
  }
}

extension WindowTests {
  func testTopEdgeSelectionIncludesMenuBarOnEveryScreen() throws {
    let displays = Display.connected
    XCTAssertFalse(displays.isEmpty)
    for display in displays {
      let image = try testFrame(
        width: Int(display.bounds.width * display.scale),
        height: Int(display.bounds.height * display.scale)
      ).image
      let panel = CapturePanel(frame: FrozenDisplay(display: display, image: image))
      defer { panel.close() }
      panel.orderFrontRegardless()
      XCTAssertEqual(panel.frame, display.bounds)
      XCTAssertGreaterThan(panel.level.rawValue, NSWindow.Level.statusBar.rawValue)
      XCTAssertLessThan(panel.level.rawValue, NSWindow.Level.popUpMenu.rawValue)
      let view = panel.canvas
      let start = CGPoint(x: display.bounds.width - 200, y: 0)
      let end = CGPoint(x: start.x + 150, y: 24)
      try move(.leftMouseDown, start, in: view)
      try move(.leftMouseDragged, end, in: view)
      try move(.leftMouseUp, end, in: view)
      view.layoutSubtreeIfNeeded()
      let selection = try XCTUnwrap(view.editor.selection)
      XCTAssertEqual(
        selection.rect,
        CGRect(
          x: start.x * display.scale, y: 0, width: 150 * display.scale, height: 24 * display.scale))
      let data = try Renderer.png(image, selection: selection)
      let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
      XCTAssertEqual(bitmap.pixelsHigh, Int(24 * display.scale))
      XCTAssertEqual(bitmap.pixelsWide, Int(150 * display.scale))
      if let screen = panel.screen {
        let toolbar = panel.convertToScreen(view.convert(view.toolbar.frame, to: nil))
        XCTAssertTrue(screen.visibleFrame.contains(toolbar))
      }
    }
  }
}

extension WindowTests {
  func testCaptureReceivesWindowServerHitsOverMenuBar() async throws {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    try XCTSkipIf(
      session?["CGSSessionScreenIsLocked"] as? Bool == true
        || CGDisplayIsAsleep(CGMainDisplayID()) != 0,
      "An unlocked display is required for WindowServer hit testing.")
    let display = try XCTUnwrap(Display.connected.first)
    let image = try testFrame(width: Int(display.bounds.width), height: Int(display.bounds.height))
      .image
    let panel = CapturePanel(frame: FrozenDisplay(display: display, image: image))
    defer { panel.close() }
    panel.makeKeyAndOrderFront(nil)
    panel.orderFrontRegardless()
    try await Task.sleep(for: .milliseconds(180))
    let point = CGPoint(x: display.bounds.maxX - 100, y: display.bounds.maxY - 10)
    XCTAssertEqual(
      NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0), panel.windowNumber)
  }

  func testPinsAndDialogsStayAboveCaptureAndReturnToNormal() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let board = Clipboard(TestBoard())
    let prefs = Preferences(defaults: defaults, clipboard: board, store: HistoryStore(url: nil))
    let pins = PinBoard(clipboard: board)
    let session = CaptureController(settings: prefs, pins: pins)
    defer {
      session.finish()
      for window in pins.windows { window.close() }
      prefs.history.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    let clip = try sampleClip()
    try pins.pin(clip)
    let first = try XCTUnwrap(pins.windows.first)
    XCTAssertLessThan(first.level.rawValue, NSWindow.Level.mainMenu.rawValue)
    session.present([try testFrame()], purpose: .capture)
    try pins.pin(clip)
    let dialog = TextToolPanel(tools: TextTools(board))
    defer { dialog.close() }
    for pin in pins.windows {
      XCTAssertGreaterThan(pin.level.rawValue, NSWindow.Level.pinKitCapture.rawValue)
      XCTAssertGreaterThan(dialog.level.rawValue, pin.level.rawValue)
    }
    session.finish()
    for pin in pins.windows {
      XCTAssertLessThan(pin.level.rawValue, NSWindow.Level.mainMenu.rawValue)
    }
    XCTAssertEqual(NSWindow.Level.pinKitDialog, .modalPanel)
  }
}
