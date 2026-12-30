import AppKit
import Carbon.HIToolbox
import XCTest

@testable import PinKit

@MainActor final class NavigationTests: XCTestCase {
  private func withApp(_ run: @MainActor (AppDelegate, Preferences, TestBoard) async throws -> Void)
    async throws
  {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let board = TestBoard()
    let prefs = Preferences(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    let app = AppDelegate()
    app.configure(preferences: prefs)
    defer {
      app.session.finish()
      app.session.notice.dismiss()
      for window in NSApp.windows
      where window is SettingsWindow || window is TextToolPanel || window is HistoryWindow {
        window.close()
      }
      app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
      defaults.removePersistentDomain(forName: id)
    }
    NSApp.activate(ignoringOtherApps: true)
    try await run(app, prefs, board)
  }

  func testFirstLaunchRegistersOnlyCaptureAndHistoryWithoutReadingClipboard() async throws {
    for _ in 1...2 {
      try await withApp { app, prefs, board in
        XCTAssertEqual(prefs.bindings[.capture]?.label, "⇧⌘2")
        XCTAssertEqual(prefs.bindings[.history]?.label, "⇧⌘1")
        XCTAssertEqual(prefs.bindings.count, 2)
        XCTAssertFalse(prefs.history.policy.enabled)
        XCTAssertFalse(prefs.history.policy.observes)
        let status = try XCTUnwrap(app.status)
        let menu = try XCTUnwrap(status.menu)
        app.menuNeedsUpdate(menu)
        XCTAssertTrue(status.isVisible)
        XCTAssertNil(app.session.task)
        XCTAssertEqual(board.reads, 0)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == "设置…" })
        menu.performActionForItem(at: index)
        let settings = try XCTUnwrap(NSApp.windows.first { $0 is SettingsWindow && $0.isVisible })
        settings.close()
        XCTAssertFalse(settings.isVisible)
        XCTAssertNil(app.session.task)
        XCTAssertEqual(board.reads, 0)
        XCTAssertEqual(board.writes, 0)
        XCTAssertTrue(
          Command.allCases.filter { $0 != .capture && $0 != .history }.allSatisfy {
            prefs.shortcut.active($0) == nil
          })
        XCTAssertEqual(app.applicationShouldTerminate(NSApp), .terminateNow)
      }
    }
  }

  func testCopiedTextCanReopenFromNoticeWithoutAnotherWrite() async throws {
    try await withApp { app, _, board in
      let session = try XCTUnwrap(app.session)
      session.recognizeClip = { _ in "G7302" }
      session.recognizeImage(try sampleClip())
      await session.recognition?.value
      XCTAssertEqual(board.text, "G7302")
      XCTAssertEqual(board.writes, 1)
      let notice = session.notice
      let panel = try XCTUnwrap(notice.panel)
      panel.displayIfNeeded()
      try await waitUntil { panel.occlusionState.contains(.visible) && !notice.actionFrame.isEmpty }
      let frame = notice.actionFrame
      let bounds = try XCTUnwrap(panel.contentView).bounds
      XCTAssertTrue(bounds.contains(frame))
      XCTAssertFalse(panel.isKeyWindow)
      XCTAssertFalse(panel.ignoresMouseEvents)
      print("OCR notice action", frame, "in", bounds)
      XCTAssertFalse(NSApp.windows.contains { $0 is TextToolPanel && $0.isVisible })
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: CGPoint(x: frame.midX, y: bounds.height - frame.midY),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
            pressure: 1))
        NSApp.postEvent(event, atStart: false)
      }
      try await waitUntil { notice.panel == nil }
      try await waitUntil {
        NSApp.keyWindow is TextToolPanel && NSApp.keyWindow?.firstResponder is NSTextView
      }
      let editor = try XCTUnwrap(NSApp.keyWindow as? TextToolPanel)
      XCTAssertEqual((editor.firstResponder as? NSTextView)?.string, "G7302")
      editor.close()
      XCTAssertEqual(board.writes, 1)
    }
  }

  func testAppAppearanceRoundTripPreservesHistoryAndDraftFocus() async throws {
    try await withApp { app, prefs, board in
      let old = NSApp.appearance
      defer { NSApp.appearance = old }
      let menu = try XCTUnwrap(app.status.menu)
      let tools = TextTools(prefs.history.clipboard)
      tools.json = "{\"message\":\"保留草稿\"}"
      let editor = TextToolPanel(tools: tools)
      editor.makeKeyAndOrderFront(nil)
      try await Task.sleep(for: .milliseconds(200))
      let text = try XCTUnwrap(editor.firstResponder as? NSTextView)
      text.setSelectedRange(NSRange(location: 2, length: 3))
      for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
        NSApp.appearance = NSAppearance(named: name)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(editor.effectiveAppearance.darkControls, name == .darkAqua)
        XCTAssertTrue(editor.firstResponder === text)
        XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 3))
        XCTAssertEqual(tools.json, "{\"message\":\"保留草稿\"}")
      }
      editor.close()
      for i in 1...30 { try await prefs.history.store.record(.text("sample-\(i)")) }
      app.menuNeedsUpdate(menu)
      menu.performActionForItem(
        at: try XCTUnwrap(menu.items.firstIndex { ($0.representedObject as? Command) == .history }))
      let panel = try XCTUnwrap(
        NSApp.windows.compactMap { $0 as? HistoryWindow }.first { $0.isVisible })
      await panel.model.load()
      panel.model.query = "sample"
      panel.model.step(22)
      try await Task.sleep(for: .milliseconds(250))
      let id = try XCTUnwrap(panel.model.selected)
      let responder = try XCTUnwrap(panel.firstResponder as? NSTextView)
      for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
        NSApp.appearance = NSAppearance(named: name)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(panel.effectiveAppearance.darkControls, name == .darkAqua)
        XCTAssertEqual(panel.model.selected, id)
        XCTAssertEqual(panel.model.query, "sample")
        XCTAssertTrue(panel.firstResponder === responder)
        XCTAssertTrue(panel.isVisible)
      }
      XCTAssertEqual(board.writes, 0)
    }
  }

  func testMenuBarOpensAndShowsCurrentCommands() async throws {
    try await withApp { app, _, board in
      let button = try XCTUnwrap(app.status.button)
      let menu = try XCTUnwrap(app.status.menu)
      let opened = expectation(description: "AppKit entered menu tracking")
      let token = NotificationCenter.default.addObserver(
        forName: NSMenu.didBeginTrackingNotification, object: menu, queue: .main
      ) { _ in opened.fulfill() }
      defer { NotificationCenter.default.removeObserver(token) }
      let cancel = Timer(timeInterval: 0.25, repeats: false) { [weak app] _ in
        MainActor.assumeIsolated { app?.status.menu?.cancelTrackingWithoutAnimation() }
      }
      RunLoop.main.add(cancel, forMode: .eventTracking)
      defer { cancel.invalidate() }
      button.performClick(nil)
      await fulfillment(of: [opened], timeout: 2)
      XCTAssertEqual(
        menu.items.first(where: { !$0.isHidden && !$0.isSeparatorItem })?.representedObject
          as? Command, .capture)
      XCTAssertEqual(board.writes, 0)
    }
  }
}

extension NavigationTests {
  func testHistoryHotKeyTogglesPanelWithoutEnablingCollection() async throws {
    try await withApp { app, prefs, board in
      let capture = try XCTUnwrap(prefs.shortcut.active(.capture), prefs.message ?? "")
      XCTAssertEqual(capture.code, UInt32(kVK_ANSI_2))
      XCTAssertEqual(capture.modifiers, UInt32(cmdKey | shiftKey))
      let shortcut = try XCTUnwrap(prefs.shortcut.active(.history), prefs.message ?? "")
      XCTAssertEqual(shortcut.code, UInt32(kVK_ANSI_1))
      XCTAssertEqual(shortcut.modifiers, UInt32(cmdKey | shiftKey))
      let menu = try XCTUnwrap(app.status.menu)
      app.menuNeedsUpdate(menu)
      XCTAssertTrue(menu.items.contains { $0.title == "历史    ⇧⌘1" })
      let panel = { @MainActor in NSApp.windows.first { $0 is HistoryWindow && $0.isVisible } }
      XCTAssertNil(panel())
      // On first launch the capture and history registrations get IDs 1 and 2.
      @MainActor func pressHistory() throws {
        try sendHotKeyEvent(id: 2, kind: kEventHotKeyPressed)
        try sendHotKeyEvent(id: 2, kind: kEventHotKeyReleased)
      }
      prefs.recording = .pin
      try pressHistory()
      XCTAssertNil(panel())
      prefs.recording = nil
      try pressHistory()
      let history = try XCTUnwrap(panel() as? HistoryWindow)
      await history.model.load()
      XCTAssertFalse(prefs.history.policy.enabled)
      XCTAssertFalse(prefs.history.policy.observes)
      XCTAssertEqual(board.reads, 0)
      try pressHistory()
      XCTAssertNil(panel())
      XCTAssertNil(history.contentViewController)
      XCTAssertEqual(board.writes, 0)
    }
  }
}

extension NavigationTests {
  func testScreenPermissionsUseOneSystemRequestAndNoAppDialog() async throws {
    try await withApp { app, _, board in
      let access = ScreenCapture()
      let source = try testFrame()
      let session = try XCTUnwrap(app.session)
      let status = try XCTUnwrap(app.status)
      let menu = try XCTUnwrap(status.menu)
      let item = try XCTUnwrap(menu.item(withTitle: "打开录屏权限设置…"))
      let hint = try XCTUnwrap(menu.item(withTitle: "允许录屏后，请退出并重新打开拾屏"))
      XCTAssertTrue(item.isHidden)
      XCTAssertTrue(hint.isHidden)
      var requests = 0
      var allowed = false
      session.freeze = {
        try access.authorize(
          preflight: { allowed },
          request: {
            requests += 1
            return false
          })
        return [source]
      }
      session.presentAlert = { _ in
        XCTFail("The app must not compete with the system permission prompt.")
        return .cancel
      }
      for command in [Command.capture, .ocr, .color, .capture] {
        let index = try XCTUnwrap(
          menu.items.firstIndex { $0.representedObject as? Command == command })
        menu.performActionForItem(at: index)
        let task = try XCTUnwrap(session.task)
        await task.value
        app.menuNeedsUpdate(menu)
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(item.isHidden)
        XCTAssertFalse(hint.isHidden)
        XCTAssertTrue(item.isEnabled)
        XCTAssertFalse(hint.isEnabled)
        XCTAssertEqual(status.button?.title, "录屏权限")
        XCTAssertFalse(NSApp.windows.contains { $0 is CapturePanel && $0.isVisible })
        XCTAssertNil(session.notice.panel)
        XCTAssertEqual(board.writes, 0)
        XCTAssertEqual(board.reads, 0)
      }

      allowed = true
      session.start()
      await session.task?.value
      XCTAssertEqual(requests, 1)
      XCTAssertTrue(item.isHidden)
      XCTAssertTrue(hint.isHidden)
      XCTAssertEqual(status.button?.title, "")
      XCTAssertTrue(NSApp.windows.contains { $0 is CapturePanel && $0.isVisible })
      session.finish()
      allowed = false
      session.start()
      await session.task?.value
      XCTAssertEqual(requests, 2)
      XCTAssertFalse(item.isHidden)
      XCTAssertEqual(board.writes, 0)
    }
  }
}

extension NavigationTests {
  func testLanguageMenuUpdatesOpenWindowsWithoutRebindingKeys() async throws {
    try await withApp { app, prefs, board in
      defer { LanguageSettings.shared.apply(.system, preferred: ["zh"]) }
      let menu = try XCTUnwrap(app.status.menu)
      let languages = try XCTUnwrap(menu.item(withTitle: "语言 / Language")?.submenu)
      let shortcut = prefs.shortcut.active(.capture)
      let history = prefs.history.policy
      let window = SettingsWindow(prefs)
      defer { window.close() }
      window.makeKeyAndOrderFront(nil)
      for (choice, title, settings) in [
        (AppLanguage.english, "Capture Area", "PinKit Settings"), (.chinese, "区域截图", "拾屏设置"),
      ] {
        let index = try XCTUnwrap(
          languages.items.firstIndex { $0.representedObject as? AppLanguage == choice })
        languages.performActionForItem(at: index)
        XCTAssertEqual(languages.items[index].state, .on)
        XCTAssertEqual(languages.items.filter { $0.state == .on }.count, 1)
        XCTAssertEqual(window.title, settings)
        XCTAssertTrue(menu.items.contains { $0.title.hasPrefix(title) })
        XCTAssertEqual(shortcut, prefs.shortcut.active(.capture))
        XCTAssertEqual(history, prefs.history.policy)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(board.reads, 0)
        XCTAssertEqual(board.writes, 0)
      }
    }
  }
}

extension NavigationTests {
  func testStatusTemplateHasPointerInsideViewfinder() async throws {
    try await withApp { app, _, _ in
      let icon = try XCTUnwrap(app.status.button?.image)
      XCTAssertTrue(icon.isTemplate)
      let rep = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(icon.tiffRepresentation)))
      let center = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
      XCTAssertGreaterThan(center.alphaComponent, 0.8)
      let gap = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: 1))
      XCTAssertLessThan(gap.alphaComponent, 0.2)
    }
  }
}

extension NavigationTests {
  func testMoreMenuWorksWithoutHotKeys() async throws {
    try await withApp { app, prefs, _ in
      for command in Command.allCases { prefs.update(nil, for: command) }
      let frame = try testFrame(width: 940, height: 480)
      app.session.present([frame], purpose: .capture)
      let panel = try XCTUnwrap(
        NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible })
      let view = panel.canvas
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let p = type == .leftMouseDown ? CGPoint(x: 60, y: 50) : CGPoint(x: 850, y: 300)
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
            pressure: 1))
        if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
      }
      let before = try XCTUnwrap(view.editor.selection)
      let menu = try XCTUnwrap(view.moreMenu())
      XCTAssertNotNil(menu.item(withTitle: "历史")?.image)
      XCTAssertNotNil(menu.item(withTitle: "设置…")?.image)
      XCTAssertNotNil(menu.item(withTitle: "屏幕取色")?.image)
      let i = try XCTUnwrap(menu.items.firstIndex { $0.title == "屏幕取色" })
      menu.performActionForItem(at: i)
      XCTAssertTrue(view.picking)
      view.cancelOperation(nil)
      XCTAssertEqual(view.editor.selection, before)
      app.session.toggleTools()
      XCTAssertTrue(view.hiddenTools)
      let click = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .rightMouseDown, location: .zero,
          modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1))
      view.rightMouseDown(with: click)
      XCTAssertFalse(view.hiddenTools)
      XCTAssertTrue(panel.isVisible)
    }
  }
}

extension NavigationTests {
  func testSmartPasteOpensOnceAndCancelsPendingInspection() async throws {
    try await withApp { app, prefs, board in
      let service = prefs.history.smartPaste
      let host = SmartPaste.Application(pid: 70123, bundleID: "test.editor")
      let field = PasteTarget(
        window: AXUIElementCreateApplication(10), field: AXUIElementCreateApplication(11),
        selection: NSRange(location: 0, length: 0))
      service.enabled = true
      service.trusted = { true }
      service.allowsTarget = { _ in true }
      service.frontmost = { host }
      service.secureInput = { false }
      var pause: CheckedContinuation<PasteTarget?, Never>?
      service.inspect = { _ in await withCheckedContinuation { pause = $0 } }
      let menu = try XCTUnwrap(app.status.menu)
      let index = try XCTUnwrap(
        menu.items.firstIndex { $0.representedObject as? Command == .history })
      let panel = { @MainActor in
        NSApp.windows.compactMap { $0 as? HistoryWindow }.first { $0.isVisible }
      }
      menu.performActionForItem(at: index)
      for _ in 0..<50 where pause == nil { try await Task.sleep(for: .milliseconds(10)) }
      let resume = try XCTUnwrap(pause)
      menu.performActionForItem(at: index)
      resume.resume(returning: field)
      await Task.yield()
      XCTAssertNil(panel())
      service.inspect = { _ in field }
      try await prefs.history.store.record(.text("test"))
      menu.performActionForItem(at: index)
      for _ in 0..<50 where panel()?.model.loading != false {
        try await Task.sleep(for: .milliseconds(10))
      }
      let window = try XCTUnwrap(panel())
      XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
      XCTAssertTrue(window.model.willPaste(window.model.current))
      menu.performActionForItem(at: index)
      XCTAssertNil(panel())
      XCTAssertEqual(board.writes, 0)
    }
  }
}
