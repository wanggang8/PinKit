import AppKit
@preconcurrency import ScreenCaptureKit
import SwiftUI
import XCTest

@testable import PinKit

@MainActor
final class GlassRenderingTests: XCTestCase {
  // Capture only the synthetic window created by this test. Never request display access.
  @discardableResult private func attach(_ window: NSWindow, _ name: String) async throws -> CGImage
  {
    guard #available(macOS 14.4, *) else {
      throw XCTSkip("Current-process window capture requires macOS 14.4.")
    }
    try XCTSkipIf(
      CGDisplayIsAsleep(CGMainDisplayID()) != 0,
      "WindowServer cannot composite a test window while the display is asleep.")
    NSApp.activate(ignoringOtherApps: true)
    window.contentView?.layoutSubtreeIfNeeded()
    if window.canBecomeKey { window.makeKeyAndOrderFront(nil) }
    window.orderFrontRegardless()
    window.displayIfNeeded()
    try await Task.sleep(for: .milliseconds(250))
    let content = try await SCShareableContent.currentProcess
    let match = try XCTUnwrap(
      content.windows.first {
        Int($0.windowID) == window.windowNumber
          && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
      })
    let filter = SCContentFilter(desktopIndependentWindow: match)
    let config = SCStreamConfiguration()
    config.showsCursor = false
    config.ignoreShadowsSingleWindow = true
    config.width = Int(window.frame.width)
    config.height = Int(window.frame.height)
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
    XCTAssertGreaterThanOrEqual(image.width, Int(window.frame.width) - 1)
    let png = try XCTUnwrap(
      NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    let shot = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
    return image
  }

  // 测试图卡上的图标区域为纯色，取笔画与底色的亮度比，避开单个极端像素。
  private func contrast(in image: CGImage, around point: CGPoint) throws -> Double {
    try contrast(
      in: image, x: Int(point.x) - 9...Int(point.x) + 9, y: Int(point.y) - 9...Int(point.y) + 9)
  }

  private func contrast(in image: CGImage, x xs: ClosedRange<Int>, y ys: ClosedRange<Int>) throws
    -> Double
  {
    let rect = CGRect(x: xs.lowerBound, y: ys.lowerBound, width: xs.count, height: ys.count)
    let crop = try XCTUnwrap(image.cropping(to: rect))
    let context = try XCTUnwrap(Renderer.bitmap(width: xs.count, height: ys.count))
    context.draw(crop, in: CGRect(origin: .zero, size: rect.size))
    let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    var luminance: [Double] = []
    func linear(_ channel: CGFloat) -> Double {
      channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
    for y in 0..<ys.count {
      for x in 0..<xs.count {
        let offset = y * context.bytesPerRow + x * 4
        let r = linear(CGFloat(bytes[offset]) / 255)
        let g = linear(CGFloat(bytes[offset + 1]) / 255)
        let b = linear(CGFloat(bytes[offset + 2]) / 255)
        luminance.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
      }
    }
    luminance.sort()
    return (luminance[luminance.count - 2] + 0.05) / (luminance[1] + 0.05)
  }

  private func checkHint(_ image: CGImage, x: ClosedRange<Int>, y: ClosedRange<Int>, name: String)
    throws
  {
    let ratio = try contrast(in: image, x: x, y: y)
    print("Hint contrast", name, ratio)
    XCTAssertGreaterThanOrEqual(ratio, 4.5, name)
  }

  func testCaptureAppearanceAndPixelStability() async throws {
    let frame = try testFrame(width: 820, height: 430)
    let panel = CapturePanel(frame: frame)
    defer { panel.close() }
    let view = panel.canvas
    func event(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(CGPoint(x: x, y: y), to: nil),
          modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1))
    }
    view.mouseDown(with: try event(.leftMouseDown, x: 55, y: 55))
    view.mouseUp(with: try event(.leftMouseUp, x: 757, y: 365))
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.arrow))
    view.mouseDown(with: try event(.leftMouseDown, x: 180, y: 110))
    view.mouseUp(with: try event(.leftMouseUp, x: 543, y: 248))
    let selection = try XCTUnwrap(view.editor.selection)
    let before = try Renderer.png(frame.image, selection: selection)
    for (theme, name) in [(NSAppearance.Name.aqua, "Light"), (.darkAqua, "Dark")] {
      panel.appearance = NSAppearance(named: theme)
      let image = try await attach(panel, "Capture-" + name)
      for label in ["矩形", "识别选区文字并复制", "取消截图"] {
        let button = try XCTUnwrap(bar.subviews.first { $0.toolTip == label })
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: view)
        let ratio = try contrast(in: image, around: point)
        print("Icon contrast", name, label, ratio)
        XCTAssertGreaterThanOrEqual(ratio, 3, name + " " + label)
      }
      XCTAssertEqual(view.editor.selection, selection)
      XCTAssertEqual(
        try Renderer.png(frame.image, selection: XCTUnwrap(view.editor.selection)), before)
    }
    defer { LanguageSettings.shared.apply(.system, preferred: ["zh"]) }
    LanguageSettings.shared.apply(.english)
    try await attach(panel, "EnglishCapture")
    XCTAssertEqual(view.editor.selection, selection)
    XCTAssertEqual(
      try Renderer.png(frame.image, selection: XCTUnwrap(view.editor.selection)), before)
    LanguageSettings.shared.apply(.chinese)
    view.toolbar.apply(reduceTransparency: true, increaseContrast: true, reduceMotion: true)
    try await attach(panel, "Capture-Opaque")
    XCTAssertEqual(
      try Renderer.png(frame.image, selection: XCTUnwrap(view.editor.selection)), before)
  }

  func testPanelMaterials() async throws {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let board = NSPasteboard.withUniqueName()
    let clipboard = Clipboard(board)
    let settings = Preferences(defaults: defaults, clipboard: clipboard)
    let history = HistoryService(
      defaults: defaults, clipboard: clipboard, store: HistoryStore(url: nil))
    defer {
      history.stop()
      settings.history.stop()
      settings.shortcut.stop()
      defaults.removePersistentDomain(forName: id)
      board.releaseGlobally()
    }
    let clip = try sampleClip(width: 920)
    try await history.store.record(.text("复核工具栏在不同背景上的对比度"))
    try await history.store.record(clip)
    history.policy.captures = true
    let pin = try PinWindow(
      clip: clip, screen: XCTUnwrap(NSScreen.main), offset: 0, clipboard: clipboard)
    defer { pin.close() }
    pin.showControls(true)
    try await attach(pin, "Pin-Normal")
    pin.adjustOpacity(-0.75)
    pin.showControls(true)
    pin.appearance = NSAppearance(named: .darkAqua)
    try await attach(pin, "Pin-Transparent")
    pin.orderOut(nil)
    let list = HistoryWindow(history: history, pins: PinBoard(clipboard: clipboard))
    // Keep the rendering fixture alive across focus changes. PanelInteractionTests covers dismissal.
    list.delegate = nil
    defer {
      list.delegate = list
      list.close()
    }
    await list.model.load()
    list.appearance = NSAppearance(named: .darkAqua)
    let darkList = try await attach(list, "History-Dark")
    XCTAssertEqual(list.frame.size, NSSize(width: 650, height: 460))
    try checkHint(darkList, x: 14...306, y: 422...443, name: "History-Dark")
    list.model.query = "截图"
    let selected = list.model.selected
    list.appearance = NSAppearance(named: .aqua)
    let listImage = try await attach(list, "History-Light")
    try checkHint(listImage, x: 14...306, y: 422...443, name: "History-Light")
    XCTAssertEqual(list.model.query, "截图")
    XCTAssertEqual(list.model.selected, selected)
    list.model.query = "无匹配"
    try await attach(list, "History-Empty")
    list.orderOut(nil)
    settings.registerShortcuts()
    let prefs = SettingsWindow(settings)
    defer { prefs.close() }
    prefs.appearance = NSAppearance(named: .aqua)
    let prefsImage = try await attach(prefs, "Settings-Light")
    try checkHint(prefsImage, x: 19...339, y: 380...398, name: "Settings-Light")
    prefs.appearance = NSAppearance(named: .darkAqua)
    let darkPrefs = try await attach(prefs, "Settings-Dark")
    try checkHint(darkPrefs, x: 19...339, y: 380...398, name: "Settings-Dark")
    settings.historyVisible = true
    prefs.appearance = NSAppearance(named: .darkAqua)
    try await attach(prefs, "Privacy-Dark")
    XCTAssertEqual(prefs.contentView?.frame.height, 420)
    prefs.appearance = NSAppearance(named: .aqua)
    settings.history.policy.copies = true
    settings.history.policy.external = true
    settings.history.restricted = true
    let warning = try await attach(prefs, "Privacy-Restricted")
    try checkHint(warning, x: 33...273, y: 230...246, name: "Privacy-Restricted")
    prefs.orderOut(nil)
    let tools = TextTools(clipboard)
    tools.json = "{\n  \"mode\": \"local\"\n}"
    let editor = TextToolPanel(tools: tools)
    defer { editor.close() }
    editor.appearance = NSAppearance(named: .aqua)
    let editorImage = try await attach(editor, "JSON-Light")
    try checkHint(editorImage, x: 12...123, y: 354...375, name: "JSON-Light")
    editor.appearance = NSAppearance(named: .darkAqua)
    let darkEditor = try await attach(editor, "JSON-Dark")
    try checkHint(darkEditor, x: 12...123, y: 354...375, name: "JSON-Dark")
    XCTAssertTrue(tools.json.contains("local"))
    tools.content = "{bad"
    let applied1 = await tools.apply(format: true, copy: true)
    XCTAssertFalse(applied1)
    editor.setContentSize(NSSize(width: 522, height: 282))
    let error = try await attach(editor, "JSON-Error")
    try checkHint(error, x: 16...250, y: 244...263, name: "JSON-Error")
    editor.orderOut(nil)
    let notice = Notice()
    defer { notice.dismiss() }
    notice.show("文字已复制", open: {})
    let popup = try XCTUnwrap(notice.panel)
    try await attach(popup, "Result-Notice")
  }
}

extension GlassRenderingTests {
  func testShortcutFocusRemainsAlignedAcrossStates() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let settings = Preferences(
      defaults: defaults, clipboard: Clipboard(TestBoard()), store: HistoryStore(url: nil))
    settings.update(nil, for: .capture)
    settings.registerShortcuts()
    let window = SettingsWindow(settings)
    defer {
      window.close()
      settings.shortcut.stop()
      settings.history.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    window.appearance = NSAppearance(named: .aqua)
    func capture(_ state: String) async throws -> CGRect {
      try await attach(window, "Shortcut-" + state)
      let focused = try XCTUnwrap(window.firstResponder as? NSView)
      let rect = focused.convert(focused.bounds, to: nil)
      let longestTitle = ("⌃⌥⇧⌘空格" as NSString).size(withAttributes: [
        .font: NSFont.systemFont(ofSize: NSFont.systemFontSize)
      ]).width
      XCTAssertGreaterThan(rect.width, longestTitle, state)
      print("shortcut frame", state, rect)
      return rect
    }
    func click(_ y: CGFloat) throws {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        NSApp.postEvent(
          try XCTUnwrap(
            NSEvent.mouseEvent(
              with: type, location: CGPoint(x: 385, y: y), modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
              context: nil, eventNumber: 1, clickCount: 1, pressure: 1)), atStart: false)
      }
    }
    let initial = try await capture("Idle")
    try click(window.frame.height - 177)
    let recording = try await capture("Recording")
    XCTAssertEqual(settings.recording, .capture)
    XCTAssertEqual(recording, initial)
    window.appearance = NSAppearance(named: .darkAqua)
    let dark = try await capture("Dark")
    XCTAssertEqual(dark, initial)
    window.appearance = NSAppearance(named: .aqua)
    let key = try Shortcut(code: 26, flags: [.control, .shift, .option, .command], key: "7")
    settings.update(key, for: .capture)
    let bound = try await capture("Bound")
    XCTAssertEqual(settings.bindings[.capture], key)
    XCTAssertEqual(bound, initial)
    try click(window.frame.height - 210)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(settings.recording, .pin)
    settings.update(key, for: .pin)
    XCTAssertNotNil(settings.message)
    let conflict = try await capture("Conflict")
    XCTAssertEqual(conflict.minX, initial.minX)
    XCTAssertEqual(conflict.width, initial.width)
    window.sendEvent(
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
          charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
    let cancelled = try await capture("Cancelled")
    XCTAssertNil(settings.recording)
    XCTAssertNil(settings.bindings[.pin])
    XCTAssertNil(settings.message)
    XCTAssertEqual(cancelled, conflict)
  }
}

extension GlassRenderingTests {
  func testLanguageSwitchInLiveWindows() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let board = TestBoard()
    let settings = Preferences(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    settings.registerShortcuts()
    let window = SettingsWindow(settings)
    let clip = try sampleClip()
    let pin = try PinWindow(
      clip: clip, screen: XCTUnwrap(NSScreen.main), offset: 0, clipboard: settings.history.clipboard
    )
    let tools = TextTools(settings.history.clipboard)
    tools.json = "{bad"
    let editor = TextToolPanel(tools: tools)
    let canvas = CapturePanel(frame: try testFrame(width: 820, height: 430))
    let bar = try XCTUnwrap(canvas.canvas.toolbar.controls as? CaptureBar)
    let copy = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSButton }.first { $0.title == "复制" })
    defer {
      editor.close()
      window.close()
      pin.close()
      canvas.close()
      settings.shortcut.stop()
      settings.history.stop()
      defaults.removePersistentDomain(forName: suite)
      LanguageSettings.shared.apply(.system, preferred: ["zh"])
    }
    let original = settings.bindings
    LanguageSettings.shared.apply(.system, preferred: ["zh"])
    window.appearance = NSAppearance(named: .aqua)
    try await attach(window, "LanguageChinese")
    let picker = NSPoint(x: 406, y: window.frame.height - 120)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: picker, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      NSApp.postEvent(event, atStart: false)
    }
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertEqual(LanguageSettings.shared.selection, .english)
    try await attach(window, "LanguageEnglish")
    func segmentLabels(_ view: NSView) -> [String] {
      if let picker = view as? NSSegmentedControl {
        return (0..<picker.segmentCount).compactMap { picker.label(forSegment: $0) }
      }
      return view.subviews.flatMap(segmentLabels)
    }
    let englishLabels = segmentLabels(try XCTUnwrap(window.contentView))
    XCTAssertTrue(englishLabels.contains("System"), "\(englishLabels)")
    XCTAssertFalse(englishLabels.contains("跟随系统"))
    XCTAssertEqual(window.title, "PinKit Settings")
    XCTAssertEqual(editor.title, "Format JSON")
    XCTAssertTrue(pin.title.hasPrefix("Pin · "))
    XCTAssertEqual(copy.title, "Copy")
    XCTAssertEqual(copy.accessibilityLabel(), "Copy screenshot ⌘C")
    XCTAssertEqual(settings.bindings, original)
    settings.historyVisible = true
    settings.history.policy.copies = true
    settings.history.policy.external = true
    settings.history.restricted = true
    window.appearance = NSAppearance(named: .darkAqua)
    try await attach(window, "EnglishPrivacy")
    let history = settings.history
    try await history.store.record(clip)
    let list = HistoryWindow(history: history, pins: PinBoard(clipboard: history.clipboard))
    defer { list.close() }
    await list.model.load()
    list.model.query = "screenshot"
    XCTAssertEqual(list.model.results.count, 1)
    try await attach(list, "EnglishHistory")
    list.orderOut(nil)
    window.orderOut(nil)
    let applied2 = await tools.apply(format: true, copy: false)
    XCTAssertFalse(applied2)
    editor.setContentSize(.init(width: 522, height: 282))
    try await attach(editor, "EnglishJSON")
    let text = try XCTUnwrap(editor.firstResponder as? NSTextView)
    text.setSelectedRange(.init(location: 1, length: 2))
    settings.selectLanguage(.chinese)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertTrue(editor.firstResponder === text)
    XCTAssertEqual(text.selectedRange(), NSRange(location: 1, length: 2))
    XCTAssertEqual(tools.content, "{bad")
    XCTAssertEqual(editor.title, "格式化 JSON")
    XCTAssertEqual(copy.title, "复制")
    XCTAssertEqual(pin.clip, clip)
    XCTAssertEqual(board.writes, 0)
  }
}
