import AppKit
import Carbon.HIToolbox
@preconcurrency import ScreenCaptureKit
import SwiftUI
import XCTest

@testable import PinKit

@MainActor
extension XCTestCase {
  // Capture only the synthetic window created by this test. Never request display access.
  @discardableResult func attach(_ window: NSWindow, _ name: String) async throws -> CGImage {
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
    config.colorSpaceName = CGColorSpace.sRGB
    config.ignoreShadowsSingleWindow = true
    let size = (window.sheetParent ?? window).frame.size
    config.width = Int(size.width)
    config.height = Int(size.height)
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
}

@MainActor
final class GlassRenderingTests: XCTestCase {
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
    print("Hint contrast", name, ratio, x, y)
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
    try await attach(panel, "Capture-Compact")
    bar.send(.tool(.arrow))
    view.mouseDown(with: try event(.leftMouseDown, x: 180, y: 110))
    view.mouseUp(with: try event(.leftMouseUp, x: 543, y: 248))
    let selection = try XCTUnwrap(view.editor.selection)
    let before = try Renderer.png(frame.image, selection: selection)
    for (theme, name) in [(NSAppearance.Name.aqua, "Light"), (.darkAqua, "Dark")] {
      panel.appearance = NSAppearance(named: theme)
      let image = try await attach(panel, "Capture-" + name)
      for label in ["矩形", "滚动截图", "复制文字 O", "取消截图"] {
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
    @MainActor func checkShortcutHint(_ image: CGImage, name: String) throws {
      let hint = try XCTUnwrap(settings.shortcutHintView)
      XCTAssertTrue(hint.window === prefs)
      let frame = hint.convert(hint.bounds, to: nil).integral
      XCTAssertFalse(frame.isEmpty)
      XCTAssertTrue(prefs.contentLayoutRect.contains(frame))
      try checkHint(
        image, x: Int(frame.minX)...Int(frame.maxX),
        y: (image.height - Int(frame.maxY))...(image.height - Int(frame.minY)), name: name)
    }
    let prefsImage = try await attach(prefs, "Settings-Light")
    try checkShortcutHint(prefsImage, name: "Settings-Light")
    prefs.appearance = NSAppearance(named: .darkAqua)
    let darkPrefs = try await attach(prefs, "Settings-Dark")
    try checkShortcutHint(darkPrefs, name: "Settings-Dark")
    settings.historyVisible = true
    prefs.appearance = NSAppearance(named: .darkAqua)
    try await attach(prefs, "Privacy-Dark")
    XCTAssertEqual(prefs.contentView?.frame.height, 542)
    prefs.appearance = NSAppearance(named: .aqua)
    settings.history.policy.copies = true
    settings.history.policy.external = true
    settings.history.policy.captures = true
    try await attach(prefs, "Privacy-Light")
    settings.history.restricted = true
    let warning = try await attach(prefs, "Privacy-Restricted")
    try checkHint(warning, x: 63...282, y: 284...301, name: "Privacy-Restricted")
    prefs.orderOut(nil)
    let tools = TextTools(clipboard)
    tools.json = "{\n  \"mode\": \"local\"\n}"
    let editor = TextToolPanel(tools: tools)
    defer { editor.close() }
    @MainActor func checkEditorHint(_ image: CGImage, _ frame: CGRect, name: String) throws {
      let content = editor.contentLayoutRect
      guard !frame.isEmpty, CGRect(origin: .zero, size: content.size).contains(frame) else {
        return XCTFail("\(name) outside editor: \(frame)")
      }
      let area = frame.offsetBy(dx: content.minX, dy: CGFloat(image.height) - content.maxY).integral
      try checkHint(
        image, x: Int(area.minX)...Int(area.maxX - 1), y: Int(area.minY)...Int(area.maxY - 1),
        name: name)
    }
    editor.appearance = NSAppearance(named: .aqua)
    let editorImage = try await attach(editor, "JSON-Light")
    try checkEditorHint(editorImage, tools.hintFrame, name: "JSON-Light")
    editor.appearance = NSAppearance(named: .darkAqua)
    let darkEditor = try await attach(editor, "JSON-Dark")
    try checkEditorHint(darkEditor, tools.hintFrame, name: "JSON-Dark")
    XCTAssertTrue(tools.json.contains("local"))
    tools.content = "{bad"
    let applied1 = await tools.apply(format: true, copy: true)
    XCTAssertFalse(applied1)
    editor.setContentSize(NSSize(width: 522, height: 282))
    let error = try await attach(editor, "JSON-Error")
    try checkEditorHint(error, tools.errorFrame, name: "JSON-Error")
    editor.orderOut(nil)
    tools.editingJSON = false
    tools.receiveOCR("杭州东  08:16\n上海虹桥  09:08", canRecord: false)
    let review = TextToolPanel(tools: tools, origin: .selection)
    defer { review.close() }
    try await attach(review, "OCR-Review")
    review.orderOut(nil)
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
    @MainActor func click(_ command: Command) throws {
      let button = try XCTUnwrap(
        settings.shortcutAnchors.object(forKey: command.rawValue as NSString))
      let frame = button.convert(button.bounds, to: nil)
      XCTAssertTrue(window.contentLayoutRect.contains(frame))
      let point = CGPoint(x: frame.midX, y: frame.midY)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        NSApp.postEvent(
          try XCTUnwrap(
            NSEvent.mouseEvent(
              with: type, location: point, modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
              context: nil, eventNumber: 1, clickCount: 1, pressure: 1)), atStart: false)
      }
    }
    let initial = try await capture("Idle")
    try click(.capture)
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
    try click(.pin)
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
    let copy = try XCTUnwrap(
      bar.subviews.compactMap { $0 as? NSButton }.first { $0.title == "复制图片" })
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
    let chinese = try await attach(window, "LanguageChinese")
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
    let english = try await attach(window, "LanguageEnglish")
    func segmentLabels(_ view: NSView) -> [String] {
      if let picker = view as? NSSegmentedControl {
        return (0..<picker.segmentCount).compactMap { picker.label(forSegment: $0) }
      }
      return view.subviews.flatMap(segmentLabels)
    }
    // Check both visible labels, including the separate startup-options view.
    for x in [55, 335] {
      func labelPixels(_ image: CGImage) throws -> Data {
        let rect = CGRect(x: x, y: 150, width: 100, height: 20)
        let c = try XCTUnwrap(Renderer.bitmap(width: 100, height: 20))
        c.draw(try XCTUnwrap(image.cropping(to: rect)), in: CGRect(origin: .zero, size: rect.size))
        return Data(bytes: try XCTUnwrap(c.data), count: c.bytesPerRow * 20)
      }
      XCTAssertNotEqual(try labelPixels(chinese), try labelPixels(english))
      try checkHint(english, x: x...(x + 99), y: 150...169, name: "Startup preference")
    }
    let englishLabels = segmentLabels(try XCTUnwrap(window.contentView))
    XCTAssertTrue(englishLabels.contains("System"), "\(englishLabels)")
    XCTAssertFalse(englishLabels.contains("跟随系统"))
    XCTAssertEqual(window.title, "PinKit Settings")
    XCTAssertEqual(editor.title, "Edit JSON")
    XCTAssertTrue(pin.title.hasPrefix("Pin · "))
    XCTAssertEqual(copy.title, "Copy Image")
    XCTAssertEqual(copy.accessibilityLabel(), "Copy Image ⌘C")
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
    XCTAssertEqual(editor.title, "编辑 JSON")
    XCTAssertEqual(copy.title, "复制图片")
    XCTAssertEqual(pin.clip, clip)
    XCTAssertEqual(board.writes, 0)
  }
}

extension GlassRenderingTests {
  func testScrollingControlsAndLongImage() async throws {
    let screen = try XCTUnwrap(NSScreen.main).visibleFrame
    let model = ScrollOverlay(area: screen.insetBy(dx: 240, dy: 160), screen: screen)
    let frame = try testFrame(width: 400, height: 2400)
    var accept = 0
    var cancel = 0
    model.onCopy = { accept += 1 }
    model.onDone = { XCTFail("Return should copy the assembled capture") }
    model.onCancel = { cancel += 1 }
    model.show()
    defer {
      model.close()
      LanguageSettings.shared.apply(.system, preferred: ["zh"])
    }
    let controls = try XCTUnwrap(
      NSApp.windows.first { $0.isVisible && $0.level == .pinKitCapture && $0.canBecomeKey })
    controls.appearance = NSAppearance(named: .aqua)
    model.update(.init(width: 400, height: 2400, preview: frame.image, status: .down))
    try await attach(controls, "Scroll-Light")
    XCTAssertEqual(controls.frame.height, 46)
    XCTAssertTrue(screen.contains(controls.frame))
    controls.appearance = NSAppearance(named: .darkAqua)
    LanguageSettings.shared.apply(.english)
    model.update(.init(width: 400, height: 2400, preview: frame.image, status: .tooFast))
    try await attach(controls, "Scroll-Dark")
    XCTAssertEqual(controls.frame.height, 46)
    model.update(.init(width: 400, height: 2400, preview: frame.image, status: .limit))
    try await attach(controls, "Scroll-Limit")
    XCTAssertEqual(controls.frame.height, 46)
    for code in [kVK_Return, kVK_Escape] {
      let key = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: 0, windowNumber: controls.windowNumber, context: nil, characters: "",
          charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
      controls.sendEvent(key)
    }
    XCTAssertEqual(accept, 1)
    XCTAssertEqual(cancel, 1)
    let display = Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 830, height: 540), scale: 1)
    let editor = CapturePanel(frame: FrozenDisplay(display: display, image: frame.image))
    defer { editor.close() }
    editor.canvas.selectLongImage()
    let start = try await attach(editor, "Long-Editor")
    final class Wheel: NSEvent {
      override var scrollingDeltaY: CGFloat { -3000 }
      override var hasPreciseScrollingDeltas: Bool { true }
    }
    editor.canvas.scrollWheel(with: Wheel())
    let end = try await attach(editor, "Long-End")
    // Normalize the display profile through the same sRGB renderer used for exports.
    func checkColor(_ image: CGImage, x: Int, expected: [Int]) throws {
      let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: 200, width: 1, height: 1)))
      let rgb = try XCTUnwrap(Renderer.bitmap(width: 1, height: 1))
      rgb.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      let bytes = try XCTUnwrap(rgb.data).assumingMemoryBound(to: UInt8.self)
      for channel in 0..<3 {
        XCTAssertEqual(Int(bytes[channel]), expected[channel], accuracy: 8)
      }
    }
    try checkColor(start, x: 300, expected: [255, 0, 0])
    try checkColor(end, x: 500, expected: [0, 255, 0])
    XCTAssertEqual(editor.canvas.editor.selection?.rect.height, 2400)
  }
}

extension GlassRenderingTests {
  func testSmartPasteDisclosureAndActionHints() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let prefs = Preferences(
      defaults: defaults, clipboard: Clipboard(TestBoard()), store: HistoryStore(url: nil))
    let history = prefs.history
    let paste = history.smartPaste
    paste.trusted = { false }
    paste.enabled = true
    prefs.historyVisible = true
    let window = SettingsWindow(prefs)
    try await history.store.record(.text("Project Atlas"))
    let panel = HistoryWindow(
      history: history, pins: PinBoard(clipboard: history.clipboard), preserveFocus: true)
    defer {
      panel.close()
      window.close()
      history.stop()
      defaults.removePersistentDomain(forName: suite)
      LanguageSettings.shared.apply(.system, preferred: ["zh"])
    }
    window.appearance = NSAppearance(named: .aqua)
    try await attach(window, "SmartPaste-Permission")
    LanguageSettings.shared.apply(.english)
    window.appearance = NSAppearance(named: .darkAqua)
    try await attach(window, "SmartPaste-PermissionEN")
    window.orderOut(nil)
    let app = SmartPaste.Application(pid: 70123, bundleID: "test.editor")
    paste.frontmost = { app }
    paste.trusted = { true }
    paste.webPaste = true
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    try await attach(window, "WebPaste-EN")
    LanguageSettings.shared.apply(.chinese)
    window.appearance = NSAppearance(named: .aqua)
    try await attach(window, "WebPaste-ZH")
    window.orderOut(nil)
    LanguageSettings.shared.apply(.english)
    paste.allowsTarget = { _ in true }
    paste.secureInput = { false }
    paste.inspect = { _ in
      PasteTarget(
        window: AXUIElementCreateApplication(10), field: AXUIElementCreateApplication(11),
        selection: NSRange(location: 0, length: 0))
    }
    panel.model.destination = await paste.prepare(for: app)
    await panel.model.load()
    XCTAssertTrue(panel.model.willPaste(panel.model.current))
    panel.appearance = NSAppearance(named: .darkAqua)
    try await attach(panel, "SmartPaste-EN")
    LanguageSettings.shared.apply(.chinese)
    panel.appearance = NSAppearance(named: .aqua)
    try await attach(panel, "SmartPaste-ZH")
  }
}

extension GlassRenderingTests {
  func testCaptureGuidesAndEditingStates() async throws {
    var frame = try testFrame(width: 920, height: 530)
    frame.windows = [CGRect(x: 100, y: 95, width: 550, height: 280)]
    let panel = CapturePanel(frame: frame)
    defer {
      panel.close()
      LanguageSettings.shared.apply(.system, preferred: ["zh"])
    }
    let view = panel.canvas
    let point = CGPoint(x: 450, y: 259)
    func event(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(p, to: nil),
          modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1))
    }
    for language in [AppLanguage.chinese, .english] {
      LanguageSettings.shared.apply(language)
      panel.appearance = NSAppearance(named: language == .english ? .darkAqua : .aqua)
      view.purpose = .color
      view.mouseMoved(with: try event(.mouseMoved, point))
      try await attach(panel, "Loupe-" + language.rawValue)
      view.purpose = .capture
      view.mouseMoved(with: try event(.mouseMoved, point))
      try await attach(panel, "WindowGuide-" + language.rawValue)
      XCTAssertNil(view.editor.selection)
    }
    view.mouseDown(with: try event(.leftMouseDown, point))
    view.mouseUp(with: try event(.leftMouseUp, point))
    XCTAssertEqual(view.editor.selection?.rect, frame.windows.first)
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    bar.send(.tool(.arrow))
    view.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 205, y: 170)))
    view.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 450, y: 240)))
    bar.send(.tool(.move))
    view.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 205, y: 170)))
    view.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 205, y: 170)))
    try await attach(panel, "EditMark")
    XCTAssertEqual(view.editor.selection?.marks.count, 1)
  }
}

extension GlassRenderingTests {
  func testHistoryLibraryInBothLanguages() async throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    let clipboard = Clipboard(TestBoard())
    let history = HistoryService(
      defaults: defaults, clipboard: clipboard, store: HistoryStore(url: nil))
    history.policy = HistoryPolicy(captures: true, copies: true)
    defer {
      history.stop()
      defaults.removePersistentDomain(forName: name)
      LanguageSettings.shared.apply(.system, preferred: ["zh"])
    }
    for (language, tag) in [(AppLanguage.chinese, "ZH"), (.english, "EN")] {
      LanguageSettings.shared.apply(language)
      try await history.store.clear()
      let zh = language == .chinese
      var note = Clip.text(zh ? "周五的跑步距离最长。" : "Friday was my longest run.")
      note.source = "com.apple.TextEdit"
      for item in [
        Clip.text("#1B70F6"), .text("https://example.org/run"), .text("Weekly activity   42.6 km"),
        note,
      ] {
        try await history.store.record(item)
      }
      let card = NSImage(size: NSSize(width: 640, height: 608))
      card.lockFocus()
      NSColor.white.setFill()
      NSRect(origin: .zero, size: card.size).fill()
      let ink = NSColor(srgbRed: 0.1, green: 0.19, blue: 0.35, alpha: 1)
      let blue = NSColor(srgbRed: 0.10, green: 0.44, blue: 0.96, alpha: 1)
      func label(_ value: String, _ x: Int, _ y: Int, _ size: CGFloat) {
        (value as NSString).draw(
          at: NSPoint(x: x, y: y),
          withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: ink,
          ])
      }
      label(zh ? "本周跑量" : "Weekly distance", 46, 502, 32)
      label("42.6 km", 43, 402, 78)
      for (i, height) in [90, 130, 108, 152, 220, 120, 181].enumerated() {
        let x = 48 + i * 80
        (i == 4 ? blue : blue.withAlphaComponent(0.28)).setFill()
        NSBezierPath(
          roundedRect: NSRect(x: x, y: 158, width: 46, height: height), xRadius: 9, yRadius: 9
        ).fill()
        label(
          (zh ? ["一", "二", "三", "四", "五", "六", "日"] : ["M", "T", "W", "T", "F", "S", "S"])[i],
          x + 10, 105, 25)
      }
      label(zh ? "最长距离      周五  9.2 km" : "Longest run      Fri  9.2 km", 46, 38, 27)
      card.unlockFocus()
      let image = try XCTUnwrap(card.cgImage(forProposedRect: nil, context: nil, hints: nil))
      try await history.store.record(Clip(kind: .capture, data: try Renderer.encodePNG(image)))
      let rows = try await history.store.list()
      try await history.store.star(XCTUnwrap(rows.first))
      let panel = HistoryWindow(history: history, pins: PinBoard(clipboard: clipboard))
      defer { panel.close() }
      panel.appearance = NSAppearance(named: .darkAqua)
      await panel.model.load()
      try await attach(panel, "Library-" + tag)
      XCTAssertEqual(panel.model.results.count, 5)
    }
  }
}
