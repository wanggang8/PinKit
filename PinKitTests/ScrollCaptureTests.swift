import AppKit
@preconcurrency import ScreenCaptureKit
import XCTest

@testable import PinKit

private func page(width: Int = 420, height: Int = 1200) throws -> CGImage {
  let canvas = try XCTUnwrap(Renderer.bitmap(width: width, height: height))
  for y in 0..<height {
    canvas.setFillColor(
      CGColor(
        srgbRed: CGFloat(y % 255) / 255,
        green: CGFloat(y / 255) / 255, blue: 0.3, alpha: 1))
    canvas.fill(CGRect(x: 0, y: y, width: width, height: 1))
  }
  return try XCTUnwrap(canvas.makeImage())
}

private func crop(_ image: CGImage, from y: Int, height: Int = 400) throws -> CGImage {
  try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: height)))
}

private func pixels(_ image: CGImage) throws -> Data {
  let c = try XCTUnwrap(Renderer.bitmap(width: image.width, height: image.height))
  c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  return Data(bytes: try XCTUnwrap(c.data), count: c.bytesPerRow * c.height)
}

@MainActor final class StitchingTests: XCTestCase {
  func testWheelStepKeepsTheSettledFrameInsteadOfAnOvershoot() async throws {
    let image = try page(width: 1701, height: 1200)
    let s = ScrollStitcher()
    let buffer = ScrollFrameBuffer()
    let start = try crop(image, from: 0, height: 649)
    let overshoot = try crop(image, from: 218, height: 649)
    let settled = try crop(image, from: 216, height: 649)
    _ = try await s.append(start)
    let post = ContinuousClock.now
    buffer.submit(overshoot, receivedAt: .now)
    let next = Task { try await buffer.take(after: post) }
    await Task.yield()
    buffer.submit(settled, receivedAt: .now)
    let sample = try await next.value
    let accepted = try await s.append(XCTUnwrap(sample).image, automatic: .down)
    XCTAssertEqual(accepted?.height, 865)
    let duplicate = try await buffer.take(after: nil)
    XCTAssertNil(duplicate)
    let result = try await s.finish()
    XCTAssertEqual(try pixels(result), try pixels(crop(image, from: 0, height: 865)))
  }

  func testSmallReboundsNeverCancelTheNextWheelStepOrDuplicatePixels() async throws {
    let image = try page(width: 1701, height: 1085)
    for direction in [ScrollDirection.down, .up] {
      let auto = AutoScroll(settle: .milliseconds(100))
      defer { auto.end() }
      var commands: [ScrollDirection] = []
      auto.post = { commands.append($0) }
      let stitcher = ScrollStitcher()
      func frame(_ offset: Int) throws -> CGImage {
        try crop(image, from: direction == .down ? offset : 436 - offset, height: 649)
      }
      _ = try await stitcher.append(frame(0))
      auto.update(.ready, height: 649, receivedAt: .now)
      auto.toggle(direction)
      try await waitUntil { commands.count == 1 }
      let first = try await stitcher.append(frame(218), automatic: direction)
      let p = try XCTUnwrap(first)
      XCTAssertEqual(p.height, 867)
      auto.update(p.status, height: p.height, receivedAt: .now)
      for offset in [217, 216, 218] {
        let bounce = try await stitcher.append(frame(offset), automatic: direction)
        XCTAssertNil(bounce)
      }
      try await waitUntil { commands.count == 2 }
      XCTAssertEqual(commands, [direction, direction])
      let last = try await stitcher.append(frame(436), automatic: direction)
      XCTAssertEqual(last?.height, image.height)
      let result = try await stitcher.finish()
      XCTAssertEqual(try pixels(result), try pixels(image))
    }
  }

  func testRealOppositeMotionDoesNotGetAppendedOrPickInitialDirection() async throws {
    let image = try page()
    let s = ScrollStitcher()
    _ = try await s.append(crop(image, from: 120))
    let opposite = try await s.append(crop(image, from: 60), automatic: .down)
    XCTAssertEqual(opposite?.status, .reversed)
    XCTAssertEqual(opposite?.height, 400)
    let down = try await s.append(crop(image, from: 240), automatic: .down)
    XCTAssertEqual(down?.status, .down)
    let manual = try await s.append(crop(image, from: 239))
    XCTAssertEqual(manual?.status, .reversed)
    let result = try await s.finish()
    XCTAssertEqual(try pixels(result), try pixels(crop(image, from: 120, height: 520)))
  }

  func testBothDirectionsPreserveEveryPixelAndIgnoreIdleFrames() async throws {
    let image = try page()
    let offsets = [0, 42, 141, 301, 490, 650, 800]
    for ys in [offsets, offsets.reversed().map { $0 }] {
      let stitcher = ScrollStitcher()
      for y in ys {
        let frame = try crop(image, from: y)
        let progress = try await stitcher.append(frame)
        XCTAssertEqual(progress?.height, 400 + abs(y - ys[0]))
        let duplicate = try await stitcher.append(frame)
        XCTAssertNil(duplicate)
      }
      let result = try await stitcher.finish()
      XCTAssertEqual(try pixels(result), try pixels(image))
    }
  }

  func testBadOverlapReversalAndLimitKeepLastGoodFrame() async throws {
    let image = try page()
    let s = ScrollStitcher(pixelLimit: 420 * 605)
    _ = try await s.append(crop(image, from: 0))
    let gap = try await s.append(crop(image, from: 701))
    XCTAssertEqual(gap?.status, .tooFast)
    let recover = try await s.append(crop(image, from: 200))
    XCTAssertEqual(recover?.status, .down)
    let reverse = try await s.append(crop(image, from: 80))
    XCTAssertEqual(reverse?.status, .reversed)
    let limit = try await s.append(crop(image, from: 300))
    XCTAssertEqual(limit?.status, .limit)
    let finished = try await s.finish()
    XCTAssertEqual(try pixels(finished), try pixels(crop(image, from: 0, height: 600)))
  }

  func testTextEdgeNoiseDoesNotPreventAJoinOrHideChangedContent() async throws {
    let source = try page()
    for difference in [2, 80] {
      let stitcher = ScrollStitcher()
      _ = try await stitcher.append(crop(source, from: 0))
      let frame = try XCTUnwrap(Renderer.bitmap(width: 420, height: 400))
      frame.draw(try crop(source, from: 120), in: CGRect(x: 0, y: 0, width: 420, height: 400))
      let bytes = try XCTUnwrap(frame.data).assumingMemoryBound(to: UInt8.self)
      for y in stride(from: 0, to: 280, by: 3) {
        for x in 100..<106 { bytes[y * frame.bytesPerRow + x * 4 + 2] += UInt8(difference) }
      }
      let progress = try await stitcher.append(XCTUnwrap(frame.makeImage()))
      XCTAssertEqual(progress?.status, difference == 2 ? .down : .tooFast)
      let result = try await stitcher.finish()
      let expected = try crop(source, from: 0, height: difference == 2 ? 520 : 400)
      XCTAssertEqual(try pixels(result), try pixels(expected))
    }
  }

  func testOverlappingRowsSurviveDitheringButRejectDifferentContent() async throws {
    let size = CGRect(x: 0, y: 0, width: 160, height: 400)
    func frame(from offset: Int, background: CGFloat) throws -> CGImage {
      let canvas = try XCTUnwrap(Renderer.bitmap(width: 160, height: 400))
      canvas.setFillColor(CGColor(gray: background, alpha: 1))
      canvas.fill(size)
      canvas.setFillColor(CGColor(gray: 0.1, alpha: 1))
      for y in 0..<400 {
        let row = y + offset
        let x = 12 + row % 37
        canvas.fill(CGRect(x: x, y: 399 - y, width: 18 + row % 47, height: 1))
      }
      return try XCTUnwrap(canvas.makeImage())
    }
    let first = try frame(from: 0, background: 0.9)
    let next = try frame(from: 97, background: 0.9 + 2.0 / 255)
    let stitcher = ScrollStitcher()
    _ = try await stitcher.append(first)
    let redraw = try frame(from: 0, background: 0.9 + 2.0 / 255)
    let still = try await stitcher.append(redraw)
    XCTAssertNil(still)
    let changed = try await stitcher.append(frame(from: 97, background: 0.6))
    XCTAssertEqual(changed?.status, .tooFast)
    let progress = try await stitcher.append(next)
    XCTAssertEqual(progress?.height, 497)
    let output = try await stitcher.finish()
    XCTAssertEqual(try pixels(crop(output, from: 0)), try pixels(first))
    XCTAssertEqual(
      try pixels(crop(output, from: 400, height: 97)),
      try pixels(crop(next, from: 303, height: 97)))
  }

  func testNoFalseJoinOnBlankOrRepetitiveContent() async throws {
    let c = try XCTUnwrap(Renderer.bitmap(width: 200, height: 400))
    let s = ScrollStitcher()
    for i in 0..<2 {
      for y in 0..<400 {
        c.setFillColor(CGColor(gray: (y + i) % 10 == 0 ? 0 : 1, alpha: 1))
        c.fill(CGRect(x: 0, y: y, width: 200, height: 1))
      }
      let progress = try await s.append(XCTUnwrap(c.makeImage()))
      XCTAssertEqual(progress?.status, i == 0 ? .ready : .tooFast)
      XCTAssertEqual(progress?.height, 400)
    }
  }
}

@MainActor final class ScrollCaptureTests: XCTestCase {
  func testLiveWindowSettlesEachAutomaticStepAndStopsAtEnd() async throws {
    guard #available(macOS 14.4, *) else { throw XCTSkip("Requires current-process capture") }
    let screen = try XCTUnwrap(NSScreen.main)
    let size = CGSize(width: 350, height: 240)
    let width = Int(size.width * screen.backingScaleFactor)
    let height = Int(size.height * screen.backingScaleFactor)
    let source = try page(width: width, height: height * 2)
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.hasShadow = false
    let picture = NSImageView(frame: CGRect(origin: .zero, size: size))
    window.contentView = picture
    window.center()
    func show(_ y: Int) throws {
      picture.image = NSImage(cgImage: try crop(source, from: y, height: height), size: size)
      window.displayIfNeeded()
    }
    try show(0)
    window.orderFront(nil)
    let auto = AutoScroll()
    let session = ScrollCapture(area: window.frame, screen: screen.visibleFrame, autoScroll: auto)
    defer {
      session.close()
      window.close()
    }
    var steps = 0
    auto.post = { direction in
      XCTAssertEqual(direction, .down)
      steps += 1
      if steps == 1 {
        try show(height / 2 + 2)
      } else if steps == 2 {
        try show(height)
      }
    }
    let finished = expectation(description: "The two viewports form one image")
    session.onFinish = { result in
      defer { finished.fulfill() }
      guard case .success(let image) = result else { return XCTFail("Missing stitched image") }
      XCTAssertEqual(image.width, width)
      XCTAssertEqual(image.height, height * 2)
    }
    let display = Display(id: 1, bounds: screen.frame, scale: screen.backingScaleFactor)
    session.start(display: display, rect: CGRect(x: 0, y: 0, width: width, height: height)) {
      _, _ in
      let content = try await SCShareableContent.currentProcess
      let target = try XCTUnwrap(content.windows.first { Int($0.windowID) == window.windowNumber })
      let config = SCStreamConfiguration()
      config.width = width
      config.height = height
      return (SCContentFilter(desktopIndependentWindow: target), config)
    }
    try await waitUntil { session.progress?.status == .ready }
    auto.toggle()
    try await waitUntil { steps == 1 }
    try await Task.sleep(for: .milliseconds(50))
    try show(height / 2)
    try await waitUntil { auto.state == .stalled }
    XCTAssertEqual(steps, 3)
    XCTAssertEqual(session.progress?.height, height * 2)
    session.complete()
    await fulfillment(of: [finished], timeout: 3)
  }

  func testLiveWindowScrollAndEditWithQuickCopyEnabled() async throws {
    try await capture(interrupt: false)
  }

  func testInterruptedCaptureKeepsAcceptedPixels() async throws {
    try await capture(interrupt: true)
  }

  private func capture(interrupt: Bool) async throws {
    guard #available(macOS 14.4, *) else { throw XCTSkip("Requires current-process capture") }
    let before = try XCTUnwrap(NSScreen.main)
    let scale = before.backingScaleFactor
    let size = CGSize(width: 320, height: 200)
    let width = Int(size.width * scale)
    let height = Int(size.height * scale)
    let source = try page(width: width, height: height * 2)
    let target = NSWindow(
      contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
      backing: .buffered, defer: false)
    target.isReleasedWhenClosed = false
    target.hasShadow = false
    let picture = NSImageView(frame: CGRect(origin: .zero, size: size))
    target.contentView = picture
    target.center()
    func show(_ y: Int) throws {
      picture.image = NSImage(cgImage: try crop(source, from: y, height: height), size: size)
      target.displayIfNeeded()
    }
    try show(0)
    target.orderFront(nil)
    let board = TestBoard()
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let prefs = Preferences(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    prefs.quick = true
    let controller = CaptureController(
      settings: prefs, pins: PinBoard(clipboard: prefs.history.clipboard))
    defer {
      controller.finish()
      controller.notice.dismiss()
      target.close()
      prefs.history.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    controller.presentAlert = { alert in
      XCTFail(alert.informativeText)
      return .cancel
    }
    controller.scrollSource = { _, rect in
      let content = try await SCShareableContent.currentProcess
      let match = try XCTUnwrap(content.windows.first { Int($0.windowID) == target.windowNumber })
      let config = SCStreamConfiguration()
      config.width = width
      config.height = height
      XCTAssertEqual(rect.size, CGSize(width: width, height: height))
      return (SCContentFilter(desktopIndependentWindow: match), config)
    }
    let bounds = CGRect(origin: before.frame.origin, size: CGSize(width: 780, height: 500))
    let frame = FrozenDisplay(
      display: Display(id: 1, bounds: bounds, scale: scale),
      image: try testFrame(width: Int(780 * scale), height: Int(500 * scale)).image)
    controller.present([frame], purpose: .scroll)
    let canvas = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible }?.canvas)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let p = type == .leftMouseDown ? CGPoint(x: 20, y: 40) : CGPoint(x: 340, y: 240)
      let e = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: canvas.convert(p, to: nil),
          modifierFlags: [], timestamp: 0, windowNumber: try XCTUnwrap(canvas.window).windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      if type == .leftMouseDown { canvas.mouseDown(with: e) } else { canvas.mouseUp(with: e) }
    }
    let session = try XCTUnwrap(controller.scrolling)
    for y in [0, height / 2, height] {
      if y != 0 { try show(y) }
      for _ in 0..<100 {
        if session.progress?.height == height + y || controller.scrolling == nil { break }
        try await Task.sleep(for: .milliseconds(25))
      }
      guard session.progress?.height == height + y else {
        XCTFail("Missing scroll progress")
        return
      }
    }
    XCTAssertEqual(board.writes, 0)
    if interrupt {
      session.interrupt(CancellationError())
      try show(height / 2)
      try await Task.sleep(for: .milliseconds(220))
      XCTAssertEqual(session.progress?.height, height * 2)
    }
    session.complete()
    for _ in 0..<100 {
      if controller.scrolling == nil { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    let editor = try XCTUnwrap(controller.activeCanvas)
    XCTAssertTrue(editor.longImage)
    XCTAssertEqual(editor.editor.selection?.rect.size, CGSize(width: width, height: height * 2))
    XCTAssertEqual(board.writes, 0)
    let original = try Renderer.png(
      editor.frameImage.image, selection: XCTUnwrap(editor.editor.selection))
    let bar = try XCTUnwrap(editor.toolbar.controls as? CaptureBar)
    bar.send(.tool(.rectangle))
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let point = type == .leftMouseDown ? CGPoint(x: 300, y: 110) : CGPoint(x: 460, y: 190)
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: editor.convert(point, to: nil),
          modifierFlags: [], timestamp: 0, windowNumber: try XCTUnwrap(editor.window).windowNumber,
          context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1))
      if type == .leftMouseDown {
        editor.mouseDown(with: event)
      } else {
        editor.mouseUp(with: event)
      }
    }
    XCTAssertEqual(editor.editor.selection?.marks.count, 1)
    var saved: Data?
    controller.savePNG = {
      saved = $0
      return true
    }
    editor.output(.save)
    await controller.task?.value
    XCTAssertNotNil(saved)
    XCTAssertNotEqual(saved, original)
    XCTAssertEqual(board.writes, 0)
    editor.output(.copy)
    await controller.task?.value
    XCTAssertEqual(board.writes, 1)
    let png = try XCTUnwrap(board.items.first?.data(forType: .png))
    XCTAssertEqual(png, saved)
    let result = try Clip(kind: .capture, data: png).image()
    XCTAssertEqual(result.height, height * 2)
    XCTAssertEqual(result.width, width)
  }
}

extension StitchingTests {
  func testOnlyTheSelectedDisplayLocalAreaIsRequested() {
    let pixels = CGRect(x: 437, y: 126, width: 769, height: 801)
    XCTAssertEqual(
      ScrollCapture.sourceRect(pixels: pixels, scale: 2),
      CGRect(x: 218.5, y: 63, width: 384.5, height: 400.5))
    XCTAssertEqual(ScrollCapture.sourceRect(pixels: pixels, scale: 1), pixels)
  }

  func testScrollingTheEditorKeepsTheOriginalPixelSpace() {
    let bounds = CGRect(x: 60, y: 30, width: 900, height: 600)
    let size = CGSize(width: 1120, height: 15600)
    let space = ImageSpace(pixels: size, bounds: bounds, scrollOffset: 240, pixelScale: 2)
    XCTAssertEqual(space.pixel(CGPoint(x: 230, y: 30)), CGPoint(x: 0, y: 480))
    let end = ImageSpace(pixels: size, bounds: bounds, scrollOffset: 10000, pixelScale: 2)
    XCTAssertEqual(end.viewport.maxY, bounds.maxY)
    XCTAssertEqual(end.pixel(CGPoint(x: 790, y: 630)), CGPoint(x: 1120, y: 15600))
  }
}

extension StitchingTests {
  func testRedrawnFixedBarsStayInPlaceInBothDirections() async throws {
    let image = try page()
    for offsets in [[0, 145, 300, 500, 710, 800], [800, 710, 500, 300, 145, 0]] {
      let stitcher = ScrollStitcher()
      for (index, offset) in offsets.enumerated() {
        let frame = try XCTUnwrap(Renderer.bitmap(width: 420, height: 400))
        frame.draw(try crop(image, from: offset), in: CGRect(x: 0, y: 0, width: 420, height: 400))
        frame.draw(
          try crop(image, from: 0, height: 52), in: CGRect(x: 0, y: 348, width: 420, height: 52))
        frame.draw(
          try crop(image, from: 1152, height: 48), in: CGRect(x: 0, y: 0, width: 420, height: 48))
        if index > 0 {
          let bytes = try XCTUnwrap(frame.data).assumingMemoryBound(to: UInt8.self)
          for y in 0..<400 where y < 52 || y >= 352 {
            for x in 0..<420 { bytes[y * frame.bytesPerRow + x * 4 + 2] += UInt8(1 + index % 2) }
          }
        }
        let result = try await stitcher.append(XCTUnwrap(frame.makeImage()))
        XCTAssertEqual(result?.height, 400 + abs(offset - offsets[0]))
      }
      let export = try await stitcher.finish()
      XCTAssertEqual(try pixels(export), try pixels(image))
    }
  }

  func testFixedHeaderAndFooterArePresentExactlyOnceInEitherDirection() async throws {
    let image = try page()
    let offsets = [0, 67, 210, 240, 360, 500, 600, 770, 800]
    for ys in [offsets, offsets.reversed().map({ $0 })] {
      let stitcher = ScrollStitcher()
      for y in ys {
        let frame = try XCTUnwrap(Renderer.bitmap(width: 420, height: 400))
        frame.draw(try crop(image, from: y), in: CGRect(x: 0, y: 0, width: 420, height: 400))
        frame.draw(
          try crop(image, from: 0, height: 61), in: CGRect(x: 0, y: 339, width: 420, height: 61))
        frame.draw(
          try crop(image, from: 1156, height: 44), in: CGRect(x: 0, y: 0, width: 420, height: 44))
        let progress = try await stitcher.append(XCTUnwrap(frame.makeImage()))
        XCTAssertEqual(progress?.height, 400 + abs(y - ys[0]))
      }
      let result = try await stitcher.finish()
      XCTAssertEqual(try pixels(result), try pixels(image))
    }
  }
}

extension ScrollCaptureTests {
  func testScrollingControlsLeaveSourceWindowKeyAndAvoidSelection() async throws {
    let screen = try XCTUnwrap(NSScreen.main).visibleFrame
    let area = CGRect(
      x: screen.minX + 16, y: screen.minY + 16, width: 220, height: screen.height - 32)
    let window = NSWindow(contentRect: area, styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    NSApp.activate(ignoringOtherApps: true)
    window.level = .floating
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    window.displayIfNeeded()
    let mid = CGPoint(x: area.midX, y: area.midY)
    for _ in 0..<40 {
      if NSWindow.windowNumber(at: mid, belowWindowWithWindowNumber: 0) == window.windowNumber {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertEqual(
      NSWindow.windowNumber(at: mid, belowWindowWithWindowNumber: 0), window.windowNumber)
    let overlay = ScrollOverlay(area: area, screen: screen)
    defer {
      overlay.close()
      window.close()
    }
    overlay.show()
    let controls = try XCTUnwrap(
      NSApp.windows.first { $0.isVisible && $0.level == .pinKitCapture && !$0.ignoresMouseEvents })
    XCTAssertTrue(window.isKeyWindow)
    XCTAssertFalse(controls.isKeyWindow)
    XCTAssertTrue(controls.styleMask.contains(.nonactivatingPanel))
    XCTAssertFalse(controls.frame.intersects(area))
    XCTAssertTrue(screen.contains(controls.frame))
    XCTAssertEqual(
      NSWindow.windowNumber(at: mid, belowWindowWithWindowNumber: 0), window.windowNumber)
  }
}

extension ScrollCaptureTests {
  func testUnknownOrOwnApplicationCannotStartDisplayCapture() async throws {
    let display = try XCTUnwrap(Display.connected.first)
    let rect = CGRect(x: 0, y: 0, width: 320, height: 240)
    for target in [nil, ScrollTarget(id: 1, application: .current, frame: rect)] {
      let session = ScrollCapture(area: rect, screen: display.bounds, target: target)
      defer { session.close() }
      let end = expectation(description: "rejected without reading the display")
      session.onFinish = { result in
        guard case .failure = result else {
          return XCTFail("missing explicit target error")
        }
        end.fulfill()
      }
      session.start(display: display, rect: rect)
      await fulfillment(of: [end], timeout: 2)
      XCTAssertNil(session.progress)
    }
  }
}

extension StitchingTests {
  func testDisappearingFooterCannotSilentlyHideNewRows() async throws {
    let image = try page()
    let s = ScrollStitcher()
    let footer = try crop(image, from: 1190, height: 10)
    for y in [0, 85] {
      let frame = try XCTUnwrap(Renderer.bitmap(width: 420, height: 400))
      frame.draw(try crop(image, from: y), in: CGRect(x: 0, y: 0, width: 420, height: 400))
      frame.draw(footer, in: CGRect(x: 0, y: 0, width: 420, height: 10))
      _ = try await s.append(XCTUnwrap(frame.makeImage()))
    }
    let result = try await s.append(crop(image, from: 150))
    XCTAssertEqual(result?.height, 485)
    XCTAssertEqual(result?.status, .tooFast)
    let export = try await s.finish()
    XCTAssertEqual(
      try pixels(crop(export, from: 0, height: 475)), try pixels(crop(image, from: 0, height: 475)))
    XCTAssertEqual(try pixels(crop(export, from: 475, height: 10)), try pixels(footer))
  }
}

extension ScrollCaptureTests {
  func testTargetComesFromUnderLiveCapturePanelAndNeverFromClosingAnimation() async throws {
    let screen = try XCTUnwrap(NSScreen.main)
    let area = CGRect(
      x: screen.visibleFrame.minX + 64, y: screen.visibleFrame.midY - 140, width: 380, height: 280)
    let page = NSWindow(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
    let overlay = CapturePanel(frame: try testFrame())
    page.isReleasedWhenClosed = false
    defer {
      overlay.close()
      page.close()
    }
    NSApp.activate(ignoringOtherApps: true)
    page.level = .floating
    page.orderFrontRegardless()
    overlay.setFrame(area.insetBy(dx: -48, dy: -48), display: true)
    overlay.makeKeyAndOrderFront(nil)
    overlay.orderFrontRegardless()
    let center = CGPoint(x: area.midX, y: area.midY)
    for _ in 0..<40 {
      if NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == overlay.windowNumber,
        NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: overlay.windowNumber)
          == page.windowNumber
      {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertEqual(
      NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0), overlay.windowNumber)
    let target = try ScrollTarget.below(overlay, area: area.insetBy(dx: 10, dy: 10))
    XCTAssertEqual(target.id, page.windowNumber)
    XCTAssertEqual(target.application, .current)
    XCTAssertThrowsError(try ScrollTarget.below(overlay, area: area.insetBy(dx: -20, dy: 0))) {
      error in
      guard case ScrollTargetError.outside = error else {
        return XCTFail("expected area outside window, got \(error)")
      }
    }
    overlay.close()
    XCTAssertEqual(target.id, page.windowNumber)
    page.setFrameOrigin(CGPoint(x: area.minX + 20, y: area.minY))
    for _ in 0..<40 {
      if try ScrollTarget.resolve(id: page.windowNumber) != target { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertThrowsError(try target.validate(windowAtCenter: page.windowNumber)) {
      XCTAssertEqual($0 as? ScrollTargetError, .changed)
    }
  }
}
