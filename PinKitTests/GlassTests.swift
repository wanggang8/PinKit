import AppKit
import SwiftUI
import XCTest

@testable import PinKit

@MainActor
final class GlassTests: XCTestCase {
  func testAccessibilityChangesPreserveToolbarAndCommands() throws {
    let bar = CaptureBar()
    let surface = ToolbarSurface(controls: bar, radius: 22)
    let buttons = bar.subviews.compactMap { $0 as? NSButton }
    let copy = try XCTUnwrap(buttons.first { $0.title == "复制图片" })
    var copies = 0
    bar.send = { if case .copy = $0 { copies += 1 } }
    for (reduce, contrast, motion) in [
      (false, false, false), (false, false, true), (true, false, false), (false, true, false),
      (false, false, false),
    ] {
      surface.apply(reduceTransparency: reduce, increaseContrast: contrast, reduceMotion: motion)
      surface.layoutSubtreeIfNeeded()
      XCTAssertEqual(bar.frame, surface.bounds)
      if #available(macOS 26, *), !reduce && !contrast {
        let glass = try XCTUnwrap(surface.subviews.first as? NSGlassEffectView)
        XCTAssertTrue(surface.subviews.last === bar)
        XCTAssertEqual(glass.style, .regular)
        #if compiler(>=6.4)
          if #available(macOS 27, *) { XCTAssertEqual(glass.effectIsInteractive, !motion) }
        #endif
      } else {
        XCTAssertTrue(bar.superview === surface)
        XCTAssertEqual(surface.layer?.backgroundColor?.alpha, 1)
      }
      XCTAssertEqual(surface.subviews.filter { $0 === bar }.count, 1)
      copy.performClick(nil)
    }
    XCTAssertEqual(copies, 5)
    XCTAssertTrue(buttons.allSatisfy { $0.superview === bar })
  }

  func testToolbarWrappingAndHitRegions() throws {
    _ = NSApplication.shared
    let bar = CaptureBar()
    let surface = ToolbarSurface(controls: bar, radius: 22)
    let root = NSView(frame: CGRect(x: 0, y: 0, width: 900, height: 360))
    root.addSubview(surface)
    surface.setFrameOrigin(CGPoint(x: 12, y: 18))
    for width in [900, 340, 425, 720] {
      bar.fit(width: CGFloat(width))
      surface.setFrameSize(bar.frame.size)
      surface.layoutSubtreeIfNeeded()
      XCTAssertEqual(bar.frame, surface.bounds)
      XCTAssertLessThanOrEqual(surface.frame.width, CGFloat(width))
      for button in bar.subviews.compactMap({ $0 as? NSButton })
      where button.isEnabled && !button.isHidden {
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: root)
        XCTAssertTrue(root.hitTest(point) === button, button.toolTip ?? "")
      }
      XCTAssertTrue(
        root.hitTest(bar.convert(CGPoint(x: 14, y: bar.bounds.maxY - 22), to: root)) === bar)
    }
  }

  func testPinAlphaAndOriginalPixelsAreIndependent() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let original = try sampleClip(width: 940)
    let panel = try PinWindow(
      clip: original, screen: XCTUnwrap(NSScreen.main), offset: 0, clipboard: Clipboard(board))
    defer { panel.close() }
    panel.showControls(true)
    let surface = panel.controlSurface
    XCTAssertFalse(surface.isHidden)
    XCTAssertTrue(panel.contentView!.bounds.contains(surface.frame))
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      panel.appearance = NSAppearance(named: appearance)
      panel.adjustOpacity(-0.75)
      XCTAssertEqual(panel.imageOpacity, 0.25, accuracy: 0.01)
      XCTAssertEqual(surface.alphaValue, 1)
      XCTAssertEqual(surface.superview?.alphaValue, 1)
      surface.apply(reduceTransparency: true, increaseContrast: false, reduceMotion: true)
      XCTAssertEqual(surface.layer?.backgroundColor?.alpha, 1)
      surface.apply(reduceTransparency: false, increaseContrast: false, reduceMotion: false)
      panel.copyPin()
      XCTAssertEqual(board.data(forType: .png), original.data)
    }
    panel.showControls(false)
    XCTAssertTrue(surface.isHidden)
  }

  func testIconResources() throws {
    let bundle = Bundle.main
    let sdk = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "DTSDKName") as? String)
    if !sdk.hasPrefix("macosx26.2") {
      XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleIconName") as? String, "AppIcon")
      XCTAssertNotNil(bundle.url(forResource: "Assets", withExtension: "car"))
    }
    XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String, "AppIcon")
    let legacy = try XCTUnwrap(bundle.url(forResource: "AppIcon", withExtension: "icns"))
    let icon = try XCTUnwrap(NSImage(contentsOf: legacy))
    XCTAssertTrue(icon.isValid)
  }
}

extension GlassTests {
  func testAppearanceUpdatesWithoutReplacingControls() throws {
    guard #available(macOS 26, *) else { throw XCTSkip("Requires NSGlassEffectView") }
    let panel = try CapturePanel(frame: testFrame())
    defer { panel.close() }
    let surface = panel.canvas.toolbar
    surface.apply(reduceTransparency: false, increaseContrast: false, reduceMotion: false)
    let glass = try XCTUnwrap(surface.subviews.first as? NSGlassEffectView)
    let tool = try XCTUnwrap(
      surface.controls.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "箭头" })
    for appearance in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
      panel.appearance = NSAppearance(named: appearance)
      panel.contentView?.layoutSubtreeIfNeeded()
      XCTAssertTrue(surface.subviews.last === surface.controls)
      let dark = appearance == .darkAqua
      XCTAssertEqual(
        try XCTUnwrap(glass.tintColor?.usingColorSpace(.sRGB)).redComponent, dark ? 0 : 1,
        accuracy: 0.01)
      XCTAssertEqual(
        try XCTUnwrap(tool.contentTintColor?.usingColorSpace(.sRGB)).redComponent, dark ? 1 : 0,
        accuracy: 0.01)
    }
  }

  func testTextAndNoticeLayout() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let tools = TextTools(Clipboard(board))
    tools.json = "{\"value\": 3}"
    let view = NSHostingView(
      rootView: TextToolView(tools: tools, back: {}, commit: {}, origin: .standalone))
    XCTAssertGreaterThan(view.fittingSize.width, 480)
    XCTAssertEqual(tools.content, "{\"value\": 3}")
    let notice = Notice()
    notice.show("文字已复制", open: {})
    let panel = try XCTUnwrap(notice.panel)
    XCTAssertGreaterThan(panel.frame.width, 150)
    XCTAssertLessThanOrEqual(panel.frame.width, 432)
    XCTAssertGreaterThan(panel.frame.height, 36)
    notice.dismiss()
    XCTAssertFalse(panel.isVisible)
    XCTAssertNil(notice.panel)
  }
}

extension GlassTests {
  func testMaterialAndToolbarVisibilityNeverChangeExportOrSampling() throws {
    let frame = try testFrame(width: 790, height: 450)
    let panel = CapturePanel(frame: frame)
    defer { panel.close() }
    let canvas = panel.canvas
    func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil),
          modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1))
    }
    canvas.mouseDown(with: try event(.leftMouseDown, 14, 16))
    canvas.mouseUp(with: try event(.leftMouseUp, 768, 430))
    let bar = try XCTUnwrap(canvas.toolbar.controls as? CaptureBar)
    bar.send(.ink(.white))
    bar.send(.tool(.rectangle))
    canvas.mouseDown(with: try event(.leftMouseDown, 98, 130))
    canvas.mouseUp(with: try event(.leftMouseUp, 410, 310))
    let selection = try XCTUnwrap(canvas.editor.selection)
    XCTAssertTrue(canvas.editor.canUndo)
    let png = try Renderer.png(frame.image, selection: selection)
    let point = CGPoint(x: 670, y: 384)
    let hex = try ColorSampler.hex(frame.image, at: point)
    for opaque in [false, true, false] {
      panel.appearance = NSAppearance(named: opaque ? .darkAqua : .aqua)
      canvas.toolbar.apply(reduceTransparency: opaque, increaseContrast: false, reduceMotion: true)
      for hidden in [false, true] {
        if canvas.hiddenTools != hidden { canvas.toggleTools() }
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.toolbar.isHidden, hidden)
        XCTAssertTrue(canvas.editor.canUndo)
        XCTAssertEqual(canvas.editor.selection, selection)
        XCTAssertEqual(try ColorSampler.hex(canvas.frameImage.image, at: point), hex)
        XCTAssertEqual(
          try Renderer.png(canvas.frameImage.image, selection: XCTUnwrap(canvas.editor.selection)),
          png)
      }
    }
  }
}

extension GlassTests {
  func testInkSwatchNamesEveryColorAndHasVisibleEdge() throws {
    let bar = CaptureBar()
    let swatch = try XCTUnwrap(
      bar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "标注颜色" })
    var names = Set<String>()
    for ink in Ink.allCases {
      bar.update(.pencil, ink: ink, editor: Editor())
      let name = try XCTUnwrap(swatch.accessibilityValue() as? String)
      XCTAssertFalse(name.isEmpty)
      names.insert(name)
      XCTAssertFalse(try XCTUnwrap(swatch.image).isTemplate)
    }
    XCTAssertEqual(names.count, Ink.allCases.count)
  }
}

extension GlassTests {
  func testRecognitionNoticeStaysNearToolbarAndOutsideSelection() {
    let screen = CGRect(x: -1600, y: 90, width: 1600, height: 930)
    let fallback = CGRect(x: -900, y: 950, width: 200, height: 52)
    let selection = CGRect(x: -1300, y: 330, width: 800, height: 388)
    for controls in [
      CGRect(x: -1160, y: 270, width: 660, height: 46),
      CGRect(x: -1160, y: 732, width: 660, height: 46),
    ] {
      let notice = Notice.frame(
        near: controls, selection: selection, visible: screen, fallback: fallback)
      XCTAssertTrue(screen.contains(notice))
      XCTAssertFalse(controls.intersects(notice))
      XCTAssertFalse(selection.intersects(notice))
      XCTAssertEqual(notice.midX, controls.midX)
      XCTAssertEqual(min(abs(controls.minY - notice.maxY), abs(notice.minY - controls.maxY)), 8)
    }
    let top = CGRect(x: -1120, y: 948, width: 660, height: 54)
    let notice = Notice.frame(near: top, selection: screen, visible: screen, fallback: fallback)
    XCTAssertTrue(screen.contains(notice))
    XCTAssertFalse(top.intersects(notice))
  }
}
