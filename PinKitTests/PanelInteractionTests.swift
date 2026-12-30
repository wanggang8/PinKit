import AppKit
import Carbon.HIToolbox
import XCTest

@testable import PinKit

@MainActor
extension XCTestCase {
  func waitUntil(
    _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertTrue(condition(), file: file, line: line)
  }
}

@MainActor final class PanelInteractionTests: XCTestCase {
  private func withPreferences(_ run: @MainActor (Preferences, TestBoard) async throws -> Void)
    async throws
  {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let board = TestBoard()
    let prefs = Preferences(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    defer {
      prefs.history.stop()
      prefs.shortcut.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    NSApp.activate(ignoringOtherApps: true)
    try await run(prefs, board)
  }

  private func key(
    _ code: Int, _ text: String, in window: NSWindow, flags: NSEvent.ModifierFlags = []
  ) throws {
    window.sendEvent(
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: text,
          charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code))))
  }

  private func click(_ window: NSWindow, at point: CGPoint, flags: NSEvent.ModifierFlags = [])
    throws
  {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: flags,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      NSApp.postEvent(event, atStart: false)
    }
  }

  private func clickSheetControl(_ id: String, in sheet: NSWindow, history: HistoryService)
    async throws
  {
    try await waitUntil {
      sheet.isKeyWindow && sheet.occlusionState.contains(.visible)
        && history.optionFrames[id]?.isEmpty == false
    }
    let frame = try XCTUnwrap(history.optionFrames[id])
    let bounds = try XCTUnwrap(sheet.contentView).bounds
    XCTAssertTrue(bounds.contains(frame))
    try click(sheet, at: CGPoint(x: frame.midX, y: bounds.height - frame.midY))
  }

  func testHistoryClearCancelAndConfirm() async throws {
    try await withPreferences { prefs, board in
      let store = prefs.history.store
      board.external("keep")
      try await store.record(.text("test"))
      let original = try await store.list()
      try await store.star(XCTUnwrap(original.first))
      try await store.record(.text("unstarred"))
      let beforeCleanup = try await store.list()
      XCTAssertEqual(beforeCleanup.count, 2)
      prefs.historyVisible = true
      let window = SettingsWindow(prefs)
      defer {
        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
        window.close()
      }
      window.makeKeyAndOrderFront(nil)
      try await Task.sleep(for: .milliseconds(200))
      for answer in ["取消", "清除未收藏", "清空全部历史"] {
        prefs.history.optionFrames.removeAll()
        try click(window, at: CGPoint(x: 60, y: 27))
        try await waitUntil { window.attachedSheet?.isKeyWindow == true }
        let dialog = try XCTUnwrap(window.attachedSheet)
        if #available(macOS 14.4, *), answer == "取消" {
          try await attach(dialog, "ClearHistory")
        }
        if answer == "清空全部历史" {
          try await clickSheetControl("clear.includeFavorites", in: dialog, history: prefs.history)
          try await Task.sleep(for: .milliseconds(100))
        }
        try await clickSheetControl(
          answer == "取消" ? "clear.cancel" : "clear.confirm", in: dialog, history: prefs.history)
        try await waitUntil { window.attachedSheet == nil && window.isKeyWindow }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(window.attachedSheet)
        let rows = try await store.list()
        if answer == "取消" {
          XCTAssertEqual(rows.map(\.id), beforeCleanup.map(\.id))
        } else if answer == "清除未收藏" {
          XCTAssertEqual(rows.map(\.id), original.map(\.id))
          XCTAssertTrue(rows.first?.star == true)
        } else {
          XCTAssertTrue(rows.isEmpty)
        }
        XCTAssertEqual(board.text, "keep")
      }
    }
  }

  func testClipboardOptionsEditExclusionsAndRapidMode() async throws {
    try await withPreferences { prefs, _ in
      prefs.history.policy = HistoryPolicy(
        copies: true, external: true, excluded: "com.apple.Safari, com.apple.TextEdit")
      prefs.historyVisible = true
      let window = SettingsWindow(prefs)
      defer {
        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
        window.close()
      }
      window.makeKeyAndOrderFront(nil)
      try await Task.sleep(for: .milliseconds(200))
      try click(window, at: CGPoint(x: 373, y: window.frame.height - 258))
      try await waitUntil { window.attachedSheet?.isKeyWindow == true }
      let options = try XCTUnwrap(window.attachedSheet)
      if #available(macOS 14.4, *) { try await attach(options, "ClipboardOptions") }
      try await clickSheetControl("files", in: options, history: prefs.history)
      try await waitUntil { prefs.history.policy.files == true }
      XCTAssertNotEqual(prefs.history.policy.rapid, true)
      try await clickSheetControl("rapid", in: options, history: prefs.history)
      try await waitUntil { prefs.history.policy.rapid == true }
      try await clickSheetControl("remove-com.apple.safari", in: options, history: prefs.history)
      try await waitUntil { prefs.history.policy.exclusions == ["com.apple.textedit"] }
      try click(options, at: CGPoint(x: 365, y: 32))
      try await waitUntil { window.attachedSheet == nil }
    }
  }

  private func clickScrollButton(_ id: String, on overlay: ScrollOverlay, in window: NSWindow)
    throws
  {
    let root = try XCTUnwrap(window.contentView)
    root.layoutSubtreeIfNeeded()
    let frame = try XCTUnwrap(overlay.buttonFrames[id], "Missing button: " + id)
    XCTAssertFalse(frame.isEmpty)
    XCTAssertTrue(root.bounds.contains(frame), "Button outside toolbar: " + id)
    try click(window, at: CGPoint(x: frame.midX, y: root.bounds.height - frame.midY))
  }

  func testScrollBarStartsPausesAndPreservesManualModeWithoutPermission() async throws {
    LanguageSettings.shared.apply(.chinese)
    let screen = try XCTUnwrap(NSScreen.main).visibleFrame
    let model = ScrollOverlay(area: screen.insetBy(dx: 240, dy: 160), screen: screen)
    let auto = AutoScroll(timeout: .seconds(5))
    var events: [ScrollDirection] = []
    var outputs: [String] = []
    model.onCopy = { outputs.append("copy") }
    model.onDone = { outputs.append("edit") }
    auto.post = { events.append($0) }
    model.show(autoScroll: auto)
    defer {
      auto.end()
      model.close()
      LanguageSettings.shared.apply(.system, preferred: ["zh"])
    }
    let controls = try XCTUnwrap(
      NSApp.windows.first { $0.isVisible && $0.level == .pinKitCapture && $0.canBecomeKey })
    let frame = try testFrame(width: 384, height: 216)
    let progress = ScrollStitcher.Progress(
      width: 3840, height: 2160, preview: frame.image, status: .ready)
    model.update(progress)
    auto.update(.ready, height: progress.height, receivedAt: .now)
    controls.appearance = NSAppearance(named: .aqua)
    try await attach(controls, "Scroll-Ready")
    let downFrame = try XCTUnwrap(model.buttonFrames["scroll.down"])
    LanguageSettings.shared.apply(.english)
    try await attach(controls, "Scroll-ReadyEN")
    LanguageSettings.shared.apply(.chinese)
    try await waitUntil { model.buttonFrames["scroll.down"] == downFrame }
    XCTAssertTrue(events.isEmpty)
    try clickScrollButton("scroll.down", on: model, in: controls)
    try await waitUntil { events == [.down] }
    try await attach(controls, "Scroll-Running")
    try clickScrollButton("scroll.action", on: model, in: controls)
    try await waitUntil { auto.state == .paused }
    try await attach(controls, "Scroll-Paused")
    LanguageSettings.shared.apply(.english)
    controls.appearance = NSAppearance(named: .darkAqua)
    try await attach(controls, "Scroll-ChooseEN")
    try clickScrollButton("scroll.up", on: model, in: controls)
    try await waitUntil { events == [.down, .up] }
    auto.update(.up, height: 3168, receivedAt: .now)
    model.update(.init(width: 3840, height: 3168, preview: frame.image, status: .up))
    try await attach(controls, "Scroll-UpEN")
    auto.update(.reversed, height: 3168, receivedAt: .now)
    model.update(.init(width: 3840, height: 3168, preview: frame.image, status: .reversed))
    try await attach(controls, "Scroll-ReversedEN")
    XCTAssertEqual(auto.state, .paused)
    let before = events
    try clickScrollButton("scroll.action", on: model, in: controls)
    try await waitUntil { events == before + [.up] }
    try clickScrollButton("scroll.action", on: model, in: controls)
    try await waitUntil { auto.state == .paused }
    LanguageSettings.shared.apply(.chinese)
    controls.appearance = NSAppearance(named: .aqua)
    try await attach(controls, "Scroll-Reversed")
    auto.post = { _ in throw ScrollWheelError.permission }
    try clickScrollButton("scroll.action", on: model, in: controls)
    try await waitUntil { auto.state == .permission }
    try await attach(controls, "Scroll-Permission")
    controls.appearance = NSAppearance(named: .darkAqua)
    LanguageSettings.shared.apply(.english)
    try await attach(controls, "Scroll-PermissionEN")
    auto.update(.up, height: 4176, receivedAt: .now)
    XCTAssertEqual(auto.state, .manual)
    XCTAssertEqual(events, before + [.up])
    XCTAssertNil(model.interruption)
    XCTAssertTrue(model.hasFrame)
    XCTAssertTrue(outputs.isEmpty)
    try clickScrollButton("scroll.copy", on: model, in: controls)
    try await waitUntil { outputs == ["copy"] }
    try clickScrollButton("scroll.edit", on: model, in: controls)
    try await waitUntil { outputs == ["copy", "edit"] }
  }

  func testRecordingTabMovesFocus() async throws {
    try await withPreferences { prefs, _ in
      let window = SettingsWindow(prefs)
      defer { window.close() }
      window.makeKeyAndOrderFront(nil)
      try await Task.sleep(for: .milliseconds(180))
      let capture = try XCTUnwrap(
        prefs.shortcutAnchors.object(forKey: Command.capture.rawValue as NSString))
      let button = capture.convert(capture.bounds, to: nil)
      try click(window, at: CGPoint(x: button.midX, y: button.midY))
      try await Task.sleep(for: .milliseconds(100))
      XCTAssertEqual(prefs.recording, .capture)
      for target in [Command.scroll, .capture] {
        let before = try XCTUnwrap(prefs.recording)
        try key(
          kVK_Tab, target == .scroll ? "\t" : "\u{19}", in: window,
          flags: target == .scroll ? [] : .shift
        )
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(prefs.recording)
        XCTAssertNotNil(window.firstResponder)
        // SwiftUI can reuse the responder. Space must start recording the newly focused command.
        try key(kVK_Space, " ", in: window)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(prefs.recording, target)
        XCTAssertNotEqual(prefs.recording, before)
      }
      try key(kVK_Escape, "\u{1b}", in: window)
      XCTAssertNil(prefs.recording)
      XCTAssertTrue(window.isKeyWindow)
      XCTAssertEqual(prefs.bindings.count, 2)
    }
  }
}

extension PanelInteractionTests {
  private enum Exit: CaseIterable { case clearButton, escape, outside, settings, copy, pin }

  private func exerciseExits(track: @MainActor (Exit, HistoryWindow) -> Void) async throws {
    try await withPreferences { prefs, board in
      let store = prefs.history.store
      let pins = PinBoard(clipboard: prefs.history.clipboard)
      defer { for pin in pins.windows { pin.close() } }
      let image = try sampleClip()
      let independent = try PinWindow(
        clip: image, screen: XCTUnwrap(NSScreen.main), offset: 0,
        clipboard: prefs.history.clipboard)
      independent.orderFront(nil)
      defer { independent.close() }
      for exit in Exit.allCases {
        try await store.clear()
        try await store.record(image)
        try await store.record(.text("remove me"))
        board.external("untouched")
        let panel = HistoryWindow(history: prefs.history, pins: pins)
        let model = panel.model
        track(exit, panel)
        var closes = 0
        panel.onClose = { closes += 1 }
        defer { panel.close() }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        try await waitUntil { panel.isKeyWindow && !model.loading }
        let target = try XCTUnwrap(model.rows.first { $0.kind == .text })
        await model.act(.remove, on: target)
        model.filter = .captures
        model.query = "截图"
        XCTAssertNotNil(model.undoItem)
        XCTAssertEqual(model.results.count, 1)
        try await Task.sleep(for: .milliseconds(100))
        switch exit {
        case .clearButton, .escape:
          if exit == .clearButton {
            try click(panel, at: CGPoint(x: panel.frame.width - 44, y: panel.frame.height - 37))
          } else {
            try key(kVK_Escape, "\u{1b}", in: panel)
          }
          try await waitUntil { model.query.isEmpty && panel.firstResponder is NSTextView }
          XCTAssertTrue(panel.isVisible)
          XCTAssertEqual(closes, 0)
          XCTAssertEqual(model.filter, .captures)
          XCTAssertNotNil(model.undoItem)
          XCTAssertEqual(model.results.count, 1)
          XCTAssertEqual(board.text, "untouched")
          try key(kVK_Escape, "\u{1b}", in: panel)
        case .outside:
          let blank = NSWindow(
            contentRect: NSRect(x: 35, y: 150, width: 150, height: 100), styleMask: [.titled],
            backing: .buffered, defer: false)
          blank.isReleasedWhenClosed = false
          defer { blank.close() }
          blank.orderFront(nil)
          try click(blank, at: CGPoint(x: 70, y: 50))
          try await waitUntil { blank.isKeyWindow }
        case .settings:
          let window = SettingsWindow(prefs)
          defer { window.close() }
          window.makeKeyAndOrderFront(nil)
          try await waitUntil { window.isKeyWindow }
        case .copy, .pin:
          let id = try XCTUnwrap(model.results.first?.id)
          try await clickHistoryControl(
            .init(id: id, action: exit == .pin ? .pin : .copy), in: panel)
        }
        try await waitUntil { closes == 1 }
        XCTAssertFalse(panel.isVisible, "\(exit)")
        XCTAssertNil(model.undoItem)
        XCTAssertTrue(model.query.isEmpty)
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertNil(model.current)
        XCTAssertNil(panel.contentViewController)
        XCTAssertTrue(independent.isVisible)
        if exit == .copy {
          XCTAssertEqual(board.items.first?.data(forType: .png), image.data)
        } else {
          XCTAssertEqual(board.text, "untouched")
        }
        if exit == .pin { XCTAssertEqual(pins.windows.count, 1) }
      }
    }
  }

  func testUndoLifetimeForEachExit() {
    var released: [Exit: () -> Bool] = [:]
    // Check weak references after XCTest's event loop drains its autorelease pool.
    autoreleasepool {
      let finished = expectation(description: "history exits")
      Task { @MainActor in
        defer { finished.fulfill() }
        do {
          try await exerciseExits { kind, panel in
            released[kind] = { [weak host = panel.contentViewController] in host == nil }
          }
        } catch { XCTFail(String(describing: error)) }
      }
      wait(for: [finished], timeout: 30)
    }
    XCTAssertEqual(released.count, Exit.allCases.count)
    for (exit, isReleased) in released { XCTAssertTrue(isReleased(), "still retained: \(exit)") }
  }

  func testHistoryKeyboardCopiesHighlightedRowWithSameSizedThumbnails() async throws {
    try await withPreferences { prefs, board in
      let store = prefs.history.store
      let original = try sampleClip()
      let source = try testFrame(width: 600, height: 400)
      var selection = try XCTUnwrap(Selection(source.display.bounds))
      selection.add(
        Annotation(
          tool: .arrow, ink: .white, width: 10,
          points: [CGPoint(x: 32, y: 42), CGPoint(x: 470, y: 260)]))
      let marked = Clip(kind: .capture, data: try Renderer.png(source.image, selection: selection))
      try await store.record(original)
      try await store.record(marked)
      let panel = HistoryWindow(
        history: prefs.history, pins: PinBoard(clipboard: prefs.history.clipboard))
      defer { panel.close() }
      panel.makeKeyAndOrderFront(nil)
      try await waitUntil { !panel.model.loading && panel.firstResponder is NSTextView }
      let entries = panel.model.rows
      XCTAssertEqual(entries.count, 2)
      let a = try await store.thumbnail(XCTUnwrap(entries.first).id, size: 100)
      let b = try await store.thumbnail(XCTUnwrap(entries.last).id, size: 100)
      XCTAssertEqual(a.width, b.width)
      XCTAssertNotEqual(a.dataProvider?.data as Data?, b.dataProvider?.data as Data?)
      panel.model.selected = entries.first?.id
      try key(kVK_DownArrow, "\u{F701}", in: panel)
      XCTAssertEqual(panel.model.selected, entries.last?.id)
      XCTAssertEqual(board.writes, 0)
      try await store.record(.text("background"))
      try key(kVK_Return, "\r", in: panel)
      try await waitUntil { !panel.isVisible }
      XCTAssertEqual(board.writes, 1)
      XCTAssertEqual(board.items.first?.data(forType: .png), original.data)
    }
  }
}

extension PanelInteractionTests {
  func testMenuAndMouseWorkflowWithNoBindings() async throws {
    try await withPreferences { prefs, board in
      prefs.update(nil, for: .capture)
      prefs.update(nil, for: .history)
      let app = AppDelegate()
      app.configure(preferences: prefs)
      let menu = try XCTUnwrap(app.status.menu)
      let session = try XCTUnwrap(app.session)
      let file = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString + ".png")
      defer {
        session.finish()
        session.notice.dismiss()
        for pin in session.pins.windows { pin.close() }
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        try? FileManager.default.removeItem(at: file)
      }
      @MainActor func choose(_ name: String) throws {
        app.menuNeedsUpdate(menu)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == name && !$0.isHidden })
        menu.performActionForItem(at: index)
      }
      let source = try testFrame(width: 800, height: 520)
      session.freeze = { [source] }
      session.savePNG = { data in
        try await ImageOutput.write(data, to: file)
        return true
      }
      session.presentAlert = { alert in
        XCTFail(alert.informativeText)
        return .cancel
      }
      XCTAssertTrue(prefs.bindings.isEmpty)
      try session.pins.pin(sampleClip())
      let reference = try XCTUnwrap(session.pins.windows.first)
      try choose("区域截图")
      await session.task?.value
      let panel = try XCTUnwrap(
        NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible })
      let view = panel.canvas
      let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
      @MainActor func drag(_ a: CGPoint, _ b: CGPoint) throws {
        XCTAssertTrue(view.hitTest(view.convert(a, to: view.superview)) === view)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
          let event = try XCTUnwrap(
            NSEvent.mouseEvent(
              with: type, location: view.convert(type == .leftMouseDown ? a : b, to: nil),
              modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
              pressure: 1))
          panel.sendEvent(event)
        }
      }
      @MainActor @discardableResult func toolbar(_ label: String) async throws -> NSView {
        view.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        let button = try XCTUnwrap(bar.subviews.first { $0.toolTip == label })
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor, label)
        let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
        try await waitUntil {
          let point = panel.convertPoint(toScreen: button.convert(center, to: nil))
          return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
            == panel.windowNumber
        }
        XCTAssertTrue(view.hitTest(button.convert(center, to: view.superview)) === button, label)
        try click(panel, at: button.convert(center, to: nil))
        return button
      }
      try await waitUntil { panel.isKeyWindow && panel.firstResponder === view }
      // Drag between pixel centers. The flipped view's top edge maps to the window's maxY.
      let pixels = view.bounds.insetBy(dx: 0.5, dy: 0.5)
      try drag(pixels.origin, CGPoint(x: pixels.maxX, y: pixels.maxY))
      XCTAssertEqual(view.editor.selection?.rect, view.bounds)
      let markup = try await toolbar("标注")
      try await waitUntil { markup.accessibilityValue() as? Int == 1 }
      let arrow = try await toolbar("箭头")
      try await waitUntil { arrow.accessibilityValue() as? Int == 1 }
      try drag(CGPoint(x: 75, y: 65), CGPoint(x: 310, y: 270))
      XCTAssertEqual(view.editor.selection?.marks.count, 1)
      let selection = try XCTUnwrap(view.editor.selection)
      XCTAssertEqual(selection.marks.first?.tool, .arrow)
      XCTAssertEqual(selection.rect, view.bounds)
      try choose("隐藏工具栏")
      XCTAssertTrue(view.hiddenTools)
      XCTAssertFalse(reference.isVisible)
      try choose("显示工具栏")
      XCTAssertFalse(view.hiddenTools)
      XCTAssertTrue(reference.isVisible)
      XCTAssertEqual(view.editor.selection, selection)
      XCTAssertTrue(view.editor.canUndo)
      let actions = bar.makeMoreMenu()
      actions.performActionForItem(
        at: try XCTUnwrap(actions.items.firstIndex { $0.title == "保存 PNG…" }))
      try await waitUntil {
        FileManager.default.fileExists(atPath: file.path) && session.task == nil
      }
      let png = try Data(contentsOf: file)
      XCTAssertEqual(png, try Renderer.png(source.image, selection: selection))
      XCTAssertEqual(board.writes, 0)
      try await toolbar("复制图片 ⌘C")
      try await waitUntil { session.activeCanvas == nil }
      XCTAssertEqual(board.items.first?.data(forType: .png), png)
      XCTAssertEqual(board.writes, 1)
    }
  }
}

extension PanelInteractionTests {
  private func clickHistoryControl(
    _ control: HistoryRowControl, in panel: HistoryWindow, flags: NSEvent.ModifierFlags = []
  ) async throws {
    try await waitUntil { panel.isKeyWindow && panel.model.rowFrames[control]?.isEmpty == false }
    let frame = try XCTUnwrap(panel.model.rowFrames[control])
    let bounds = try XCTUnwrap(panel.contentView).bounds
    XCTAssertTrue(bounds.contains(frame))
    try click(panel, at: CGPoint(x: frame.midX, y: bounds.height - frame.midY), flags: flags)
  }

  func testMouseTravelDoesNotDisplacePreviewOrArrowTarget() async throws {
    try await withPreferences { prefs, board in
      let store = prefs.history.store
      for i in 1...3 { try await store.record(.text("line-\(i)")) }
      let panel = HistoryWindow(
        history: prefs.history, pins: PinBoard(clipboard: prefs.history.clipboard))
      defer { panel.close() }
      await panel.model.load()
      panel.model.query = "line-"
      let rows = panel.model.results
      XCTAssertEqual(rows.count, 3)
      let first = try XCTUnwrap(rows.first)
      panel.model.selected = rows.last?.id
      panel.orderFrontRegardless()
      NSApp.activate(ignoringOtherApps: true)
      panel.makeKeyAndOrderFront(nil)
      try await waitUntil { panel.isKeyWindow && !panel.model.loading }
      let preview = HistoryRowControl(id: first.id, action: nil)
      try await waitUntil { panel.model.rowFrames[preview] != nil }
      let frame = try XCTUnwrap(panel.model.rowFrames[preview])
      let point = CGPoint(x: 110, y: panel.frame.height - frame.midY)
      panel.sendEvent(
        try XCTUnwrap(
          NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 0,
            pressure: 0)))
      XCTAssertEqual(panel.model.selected, rows.last?.id)
      XCTAssertEqual(board.writes, 0)
      try await clickHistoryControl(preview, in: panel)
      try await waitUntil { panel.model.selected == first.id }
      XCTAssertEqual(board.writes, 0)
      try key(kVK_DownArrow, "\u{F701}", in: panel)
      try await Task.sleep(for: .milliseconds(180))
      XCTAssertEqual(panel.model.current?.title, "line-2")
      try key(kVK_Return, "\r", in: panel)
      try await waitUntil { !panel.isVisible }
      XCTAssertEqual(board.text, "line-2")
      XCTAssertEqual(board.writes, 1)
    }
  }

  func testHistoryMarkedTextAndEscapeStayInsideEditor() async throws {
    try await withPreferences { prefs, board in
      try await prefs.history.store.record(.text("safe"))
      let panel = HistoryWindow(
        history: prefs.history, pins: PinBoard(clipboard: prefs.history.clipboard))
      defer { panel.close() }
      panel.makeKeyAndOrderFront(nil)
      try await waitUntil { panel.firstResponder is NSTextView && !panel.model.loading }
      let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
      XCTAssertEqual(editor.enabledTextCheckingTypes, 0)
      editor.insertText("s", replacementRange: NSRange(location: NSNotFound, length: 0))
      editor.setMarkedText(
        "a", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertTrue(editor.hasMarkedText())
      try key(kVK_Escape, "\u{1b}", in: panel)
      XCTAssertTrue(panel.isVisible)
      XCTAssertEqual(board.writes, 0)
      XCTAssertFalse(editor.hasMarkedText())
      XCTAssertEqual(editor.string, "s")
      try key(kVK_Escape, "\u{1b}", in: panel)
      try await waitUntil { panel.model.query.isEmpty }
      XCTAssertTrue(panel.isVisible)
      try key(kVK_Escape, "\u{1b}", in: panel)
      try await waitUntil { !panel.isVisible }
      XCTAssertEqual(board.writes, 0)
    }
  }
}

extension PanelInteractionTests {
  func testSmartPasteUsesOnlyExplicitConfirmationAndHonorsOption() async throws {
    enum Choice: CaseIterable { case click, optionClick, enter, optionEnter, number, cancel }
    try await withPreferences { prefs, board in
      let history = prefs.history
      let paste = history.smartPaste
      let app = SmartPaste.Application(pid: 70123, bundleID: "test.editor")
      let field = PasteTarget(
        window: AXUIElementCreateApplication(10), field: AXUIElementCreateApplication(11),
        selection: NSRange(location: 0, length: 0))
      paste.enabled = true
      paste.frontmost = { app }
      paste.secureInput = { false }
      paste.trusted = { true }
      paste.allowsTarget = { _ in true }
      paste.inspect = { _ in field }
      try await history.store.record(.text("MBH"))
      for choice in Choice.allCases {
        var inserted: [String] = []
        let count = board.writes
        let panel = HistoryWindow(
          history: history, pins: PinBoard(clipboard: history.clipboard), preserveFocus: true)
        defer { panel.close() }
        panel.model.destination = await paste.prepare(for: app)
        paste.insert = { [weak panel] _, value in
          XCTAssertFalse(panel?.isVisible == true)
          inserted.append(value)
          return .success
        }
        panel.makeKeyAndOrderFront(nil)
        try await waitUntil { panel.firstResponder is NSTextView && !panel.model.loading }
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.model.willPaste(panel.model.current))
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(board.writes, count)
        switch choice {
        case .click, .optionClick:
          if #available(macOS 14.4, *) {
            try await attach(panel, choice == .click ? "SmartPaste-Click" : "SmartPaste-Option")
          }
          let id = try XCTUnwrap(panel.model.selected)
          try await clickHistoryControl(
            .init(id: id, action: .copy), in: panel,
            flags: choice == .click ? [] : .option)
        case .enter, .optionEnter:
          try key(kVK_Return, "\r", in: panel, flags: choice == .enter ? [] : .option)
        case .number:
          let event = try XCTUnwrap(
            NSEvent.keyEvent(
              with: .keyDown, location: .zero, modifierFlags: .command,
              timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "1",
              charactersIgnoringModifiers: "1",
              isARepeat: false, keyCode: UInt16(kVK_ANSI_1)))
          XCTAssertTrue(panel.performKeyEquivalent(with: event))
        case .cancel:
          try key(kVK_Escape, "\u{1b}", in: panel)
        }
        try await waitUntil { !panel.isVisible }
        XCTAssertEqual(board.writes, count + (choice == .cancel ? 0 : 1), "\(choice)")
        XCTAssertEqual(
          inserted, [.click, .enter, .number].contains(choice) ? ["MBH"] : [], "\(choice)")
      }
    }
  }
}

extension PanelInteractionTests {
  func testManualAlignmentControlsAndKeyboard() async throws {
    let screen = try XCTUnwrap(NSScreen.main).visibleFrame
    let area = screen.insetBy(dx: 240, dy: 160)
    let overlay = ScrollOverlay(area: area, screen: screen)
    let image = try testFrame(width: 620, height: 480).image
    var candidate = ScrollJoin(frame: image, seam: image, fixed: 0, direction: 0)
    candidate.overlap = 180
    var confirmed = [Int]()
    overlay.onAdjust = { [weak overlay] in overlay?.join = candidate }
    overlay.onApply = { [weak overlay] value in
      confirmed.append(value.delta)
      overlay?.join = nil
    }
    overlay.show()
    defer {
      overlay.close()
      LanguageSettings.shared.apply(.system, preferred: ["zh"])
    }
    overlay.update(.init(width: 620, height: 480, preview: image, status: .tooFast))
    let controls = try XCTUnwrap(
      NSApp.windows.first { $0.isVisible && $0.level == .pinKitCapture && $0.canBecomeKey })
    controls.appearance = NSAppearance(named: .aqua)
    try await attach(controls, "Scroll-JoinOffer")
    try clickScrollButton("scroll.action", on: overlay, in: controls)
    try await waitUntil { overlay.join != nil }
    try await attach(controls, "Scroll-Join-ZH")
    try key(kVK_Escape, "\u{1B}", in: controls)
    XCTAssertNil(overlay.join)
    XCTAssertTrue(confirmed.isEmpty)
    overlay.onAdjust()
    controls.appearance = NSAppearance(named: .darkAqua)
    LanguageSettings.shared.apply(.english)
    try await attach(controls, "Scroll-Join-EN")
    try key(kVK_Return, "\r", in: controls)
    XCTAssertEqual(confirmed, [300])
  }
}
