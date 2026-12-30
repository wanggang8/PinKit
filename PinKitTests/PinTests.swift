import AppKit
import XCTest

@testable import PinKit

func sampleClip(kind: Clip.Kind = .capture, width: Int = 600) throws -> Clip {
  let frame = try testFrame(width: width, height: 400)
  let region = try XCTUnwrap(Selection(frame.display.bounds))
  return Clip(kind: kind, data: try Renderer.png(frame.image, selection: region))
}

@MainActor final class PinTests: XCTestCase {
  func testIndependentWindowsAndUnchangedClipboard() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = Clipboard(board)
    let pins = PinBoard(clipboard: clipboard)
    defer { for pin in pins.windows { pin.close() } }
    let a = try sampleClip()
    let b = try sampleClip(kind: .image, width: 800)
    try clipboard.copy(b)
    try await pins.paste()
    try pins.pin(a)
    XCTAssertEqual(pins.windows.count, 2)
    XCTAssertEqual(board.data(forType: .png), b.data)
    let pin = pins.windows[1]
    let old = pin.frame
    pin.resize(to: 1.3, anchor: .init(x: 20, y: 30))
    XCTAssertEqual(pin.frame.minX, old.minX - 6, accuracy: 1)
    pin.adjustOpacity(-0.4)
    pin.copyPin()
    XCTAssertEqual(board.data(forType: .png), a.data)
    XCTAssertEqual(pins.windows[0].zoom, 1)
    pin.restore()
    XCTAssertEqual(pin.zoom, 1)
    XCTAssertEqual(pin.imageOpacity, 0.6, accuracy: 0.01)
    XCTAssertEqual(pin.controlSurface.alphaValue, 1)
    XCTAssertEqual(pin.contentView?.alphaValue, 1)
    pins.hidden = true
    XCTAssertFalse(pins.windows.contains(where: { $0.isVisible }))
    pins.hidden = false
    pin.close()
    XCTAssertEqual(pins.windows.count, 1)
    try clipboard.copy(.text("no image"))
    do {
      try await pins.paste()
      XCTFail("Expected no image")
    } catch { XCTAssertEqual(error as? ClipboardError, .noImage) }
    XCTAssertEqual(board.string(forType: .string), "no image")
  }

  func testProtectedClipboardImageDoesNotBecomeRecordable() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = Clipboard(board)
    var image = try sampleClip(kind: .image)
    image.canRecord = false
    try clipboard.copy(image)
    XCTAssertNil(try clipboard.snapshot(manualPin: false))
    let pin = try await clipboard.readForPin()
    XCTAssertFalse(pin.canRecord)
    try clipboard.copy(pin)
    XCTAssertNil(try clipboard.snapshot(manualPin: false))
  }
}

extension PinTests {
  func testRepeatedPinAndPanelRelease() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = Clipboard(board)
    let screen = try XCTUnwrap(NSScreen.main)
    let image = try sampleClip()
    let baseline = NSApp.windows.filter { $0 is PinWindow || $0 is CapturePanel }.count
    let db = HistoryStore(url: nil, maxCount: 100)
    for full in [false, true] {
      if full {
        for index in 0..<100 { try await db.record(.text("fixture-\(index)")) }
      }
      for i in 1...50 {
        if full {
          try await db.record(image)
          let rows = try await db.list()
          XCTAssertEqual(rows.count, 100)
          let row = try XCTUnwrap(rows.first)
          let thumbnail = try await db.thumbnail(row.id, size: 100)
          XCTAssertEqual(thumbnail.width, 100)
          let removed = try await db.remove(row)
          try await db.restore(removed)
        }
        weak var window: PinWindow?
        weak var canvas: CaptureView?
        weak var overlay: CapturePanel?
        try autoreleasepool {
          let pin = try PinWindow(clip: image, screen: screen, offset: 0, clipboard: clipboard)
          let panel = try CapturePanel(frame: testFrame())
          window = pin
          canvas = panel.canvas
          overlay = panel
          pin.close()
          panel.close()
        }
        XCTAssertNil(window)
        XCTAssertNil(canvas)
        XCTAssertNil(overlay)
        if i.isMultiple(of: 10) {
          await Task.yield()
          print(
            "Window lifecycle", full ? "100 rows" : "off", i, "cycles", "footprint", footprint())
          XCTAssertEqual(
            NSApp.windows.filter { $0 is PinWindow || $0 is CapturePanel }.count, baseline)
        }
      }
    }
  }

  private func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    XCTAssertEqual(result, KERN_SUCCESS)
    return info.phys_footprint
  }
}

extension PinTests {
  private final class Gesture: NSEvent {
    var amount: CGFloat = 0
    var precise = false
    var command = false
    override var locationInWindow: NSPoint { .init(x: 70, y: 60) }
    override var magnification: CGFloat { amount }
    override var scrollingDeltaY: CGFloat { amount }
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var modifierFlags: NSEvent.ModifierFlags { command ? .command : [] }
  }

  func testFineScrollMagnifyResetAndActivePinCommands() throws {
    let board = TestBoard()
    let pins = PinBoard(clipboard: Clipboard(board))
    defer { for pin in pins.windows { pin.close() } }
    let original = try sampleClip(width: 640)
    try pins.pin(original)
    let pin = try XCTUnwrap(pins.windows.first)
    let picture = try XCTUnwrap(pin.contentView?.subviews.first { $0 is NSImageView })
    try pins.pin(sampleClip(width: 780))
    let second = try XCTUnwrap(pins.windows.last)
    pin.makeKeyAndOrderFront(nil)
    let gesture = Gesture()
    gesture.precise = true
    gesture.amount = 1
    let anchor = pin.convertPoint(toScreen: gesture.locationInWindow)
    picture.scrollWheel(with: gesture)
    let delta = pin.zoom - 1
    XCTAssertGreaterThan(delta, 0)
    XCTAssertLessThan(delta, 0.005)
    XCTAssertEqual(pin.frame.minX + gesture.locationInWindow.x * pin.zoom, anchor.x, accuracy: 1)
    gesture.precise = false
    picture.scrollWheel(with: gesture)
    XCTAssertGreaterThan(pin.zoom - 1 - delta, delta)
    let zoom = pin.zoom
    gesture.command = true
    gesture.amount = -5
    picture.scrollWheel(with: gesture)
    XCTAssertEqual(pin.zoom, zoom)
    XCTAssertEqual(pin.imageOpacity, 0.75, accuracy: 0.001)
    gesture.command = false
    gesture.amount = 0.1
    picture.magnify(with: gesture)
    XCTAssertEqual(pin.zoom, zoom * 1.1, accuracy: 0.001)
    let area = try XCTUnwrap(pin.screen).visibleFrame
    let originalSize = CGSize(
      width: pin.frame.width / pin.zoom, height: pin.frame.height / pin.zoom)
    gesture.amount = 1
    picture.magnify(with: gesture)
    XCTAssertEqual(
      pin.zoom, min(1.6, area.width / originalSize.width, area.height / originalSize.height),
      accuracy: 0.002)
    let double = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: gesture.locationInWindow, modifierFlags: [], timestamp: 0,
        windowNumber: pin.windowNumber, context: nil, eventNumber: 2, clickCount: 2, pressure: 1))
    picture.mouseDown(with: double)
    XCTAssertEqual(pin.zoom, 1)
    XCTAssertEqual(pin.imageOpacity, 0.75, accuracy: 0.001)
    XCTAssertEqual(second.zoom, 1)
    XCTAssertEqual(second.imageOpacity, 1)
    let menu = try XCTUnwrap(picture.menu)
    XCTAssertEqual(
      try XCTUnwrap(pin.controlSurface.controls as? NSStackView).arrangedSubviews.compactMap(
        \.toolTip),
      ["复制文字", "复制图片 ⌘C", "锁定并穿透", "关闭贴图"])
    pin.adjustOpacity(-2)
    XCTAssertEqual(pin.imageOpacity, 0.25)
    pin.adjustOpacity(2)
    XCTAssertEqual(pin.imageOpacity, 1)
    XCTAssertNotNil(menu.item(withTitle: "保存 PNG…")?.action)
    let copy = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: pin.windowNumber, context: nil, characters: "c",
        charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
    XCTAssertTrue(pin.performKeyEquivalent(with: copy))
    XCTAssertEqual(board.items.first?.data(forType: .png), original.data)
    XCTAssertEqual(board.writes, 1)
    second.makeKeyAndOrderFront(nil)
    second.sendEvent(
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: second.windowNumber, context: nil, characters: "\u{1b}",
          charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
    XCTAssertEqual(pins.windows.count, 1)
    XCTAssertTrue(pins.windows.first === pin)
  }
}

extension PinTests {
  func testNewPinDoesNotRevealHiddenReferences() throws {
    let board = PinBoard(clipboard: Clipboard(TestBoard()))
    defer { for pin in board.windows { pin.close() } }
    try board.pin(sampleClip())
    board.hidden = true
    try board.pin(sampleClip())
    XCTAssertFalse(board.windows[0].isVisible)
    XCTAssertTrue(board.windows[1].isVisible)
    board.hidden = false
    XCTAssertTrue(board.windows.allSatisfy(\.isVisible))
  }
}

extension PinTests {
  func testCompactPinProvidesActionsAndUnlockEvenAtScreenEdge() throws {
    let pins = PinBoard(clipboard: Clipboard(TestBoard()))
    defer { for pin in pins.windows { pin.close() } }
    try pins.pin(sampleClip(width: 24))
    let pin = try XCTUnwrap(pins.windows.first)
    pin.showControls(true)
    XCTAssertTrue(pin.controlSurface.isHidden)
    let panel = try XCTUnwrap(pin.childWindows?.first)
    XCTAssertTrue(panel.isVisible)
    let button = try XCTUnwrap((panel.contentView as? ToolbarSurface)?.controls as? NSButton)
    XCTAssertEqual(button.accessibilityLabel(), tr("更多操作"))
    let menu = try XCTUnwrap(button.menu)
    let area = try XCTUnwrap(pin.screen?.visibleFrame)
    pin.setFrameOrigin(NSPoint(x: area.maxX - pin.frame.width, y: area.maxY - pin.frame.height))
    pins.reposition()
    XCTAssertTrue(area.contains(panel.frame))
    XCTAssertFalse(pin.frame.intersects(panel.frame))
    pin.resize(to: 0.5, anchor: .zero)
    menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == tr("恢复原始大小") }))
    XCTAssertEqual(pin.zoom, 1)
    menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == tr("锁定并穿透") }))
    XCTAssertTrue(pin.ignoresMouseEvents)
    XCTAssertFalse(panel.ignoresMouseEvents)
    pin.setFrameOrigin(NSPoint(x: area.maxX + 50_000, y: area.maxY + 50_000))
    pins.reposition()
    let restoredArea = try XCTUnwrap(pin.screen?.visibleFrame)
    XCTAssertTrue(restoredArea.contains(pin.frame))
    XCTAssertTrue(restoredArea.contains(panel.frame))
    XCTAssertEqual(button.accessibilityLabel(), tr("解锁贴图"))
    button.performClick(nil)
    XCTAssertFalse(pin.ignoresMouseEvents)
    XCTAssertEqual(button.accessibilityLabel(), tr("更多操作"))
  }
}

extension PinTests {
  func testUserVisibilitySurvivesCaptureAndUnlockAll() throws {
    let pins = PinBoard(clipboard: Clipboard(TestBoard()))
    defer { for pin in pins.windows { pin.close() } }
    try pins.pin(sampleClip(width: 950))
    let pin = try XCTUnwrap(pins.windows.first)
    pin.showControls(true)
    let lock = try XCTUnwrap(
      pin.controlSurface.controls.subviews.compactMap { $0 as? NSButton }.first {
        $0.toolTip == tr("锁定并穿透")
      })
    lock.performClick(nil)
    XCTAssertTrue(pin.ignoresMouseEvents)
    XCTAssertFalse(pin.canBecomeKey)
    XCTAssertTrue(pin.controlSurface.isHidden)
    let unlock = try XCTUnwrap(pin.childWindows?.first)
    XCTAssertTrue(unlock.isVisible)
    pins.capturing = true
    XCTAssertEqual(unlock.level, .pinKitCaptureReference)
    pins.userHidden = true
    XCTAssertFalse(pin.isVisible)
    XCTAssertFalse(unlock.isVisible)
    pins.hidden = true
    pins.capturing = false
    pins.hidden = false
    XCTAssertFalse(pin.isVisible)
    XCTAssertFalse(unlock.isVisible)
    try pins.pin(sampleClip(width: 40))
    let small = try XCTUnwrap(pins.windows.last)
    XCTAssertFalse(small.isVisible)
    let compact = try XCTUnwrap(small.childWindows?.first)
    XCTAssertFalse(compact.isVisible)
    pins.hidden = true
    pins.userHidden = false
    XCTAssertFalse(pin.isVisible)
    XCTAssertFalse(small.isVisible)
    pins.hidden = false
    XCTAssertTrue(pin.isVisible)
    XCTAssertTrue(unlock.isVisible)
    XCTAssertTrue(compact.isVisible)
    XCTAssertEqual(unlock.level, .pinKitReference)
    XCTAssertTrue(pin.ignoresMouseEvents)
    pins.userHidden = true
    pins.unlockAll()
    XCTAssertFalse(pin.isVisible)
    XCTAssertFalse(pin.ignoresMouseEvents)
    XCTAssertTrue(pin.canBecomeKey)
    XCTAssertFalse(unlock.isVisible)
    XCTAssertNil(unlock.parent)
    pins.userHidden = false
    XCTAssertTrue(pin.isVisible)
    XCTAssertTrue(compact.isVisible)
    small.close()
    XCTAssertFalse(compact.isVisible)
    XCTAssertNil(compact.parent)
  }

  func testRecognitionAndDragUseOriginalProtectedImage() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let pins = PinBoard(clipboard: Clipboard(board))
    defer { for pin in pins.windows { pin.close() } }
    try pins.clipboard.copy(.text("unchanged"))
    let revision = board.changeCount
    var image = try sampleClip(kind: .image)
    image.canRecord = false
    try pins.pin(image)
    let pin = try XCTUnwrap(pins.windows.first)
    pin.adjustOpacity(-0.6)
    pin.resize(to: 0.6, anchor: .zero)
    var received: Clip?
    pins.onRecognize = { received = $0 }
    let picture = try XCTUnwrap(pin.contentView?.subviews.first { $0 is NSImageView })
    let menu = try XCTUnwrap(picture.menu)
    menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == tr("复制文字") }))
    XCTAssertEqual(received, image)
    let destination = NSPasteboard.withUniqueName()
    defer { destination.releaseGlobally() }
    let payload = try pin.dragPayload()
    XCTAssertTrue(destination.writeObjects([payload]))
    XCTAssertEqual(destination.data(forType: .png), image.data)
    let dropped = try XCTUnwrap(NSImage(pasteboard: destination)?.representations.first)
    XCTAssertEqual(dropped.pixelsWide, 600)
    XCTAssertEqual(dropped.pixelsHigh, 400)
    XCTAssertNotNil(destination.data(forType: .init("org.nspasteboard.ConcealedType")))
    XCTAssertEqual(board.changeCount, revision)
    XCTAssertEqual(board.string(forType: .string), "unchanged")
  }

  func testLockedPinPassesWindowServerHitToUnderlyingPanel() async throws {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    try XCTSkipIf(
      session?["CGSSessionScreenIsLocked"] as? Bool == true
        || CGDisplayIsAsleep(CGMainDisplayID()) != 0, "Requires an unlocked display.")
    let pins = PinBoard(clipboard: Clipboard(TestBoard()))
    let target = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    defer {
      for pin in pins.windows { pin.close() }
      target.close()
    }
    try pins.pin(sampleClip(width: 900))
    let pin = try XCTUnwrap(pins.windows.first)
    let area = try XCTUnwrap(pin.screen?.visibleFrame)
    pin.setFrameOrigin(NSPoint(x: area.minX + 16, y: area.minY + 24))
    pins.capturing = true
    target.setFrame(pin.frame, display: true)
    target.level = .pinKitCapture
    target.hidesOnDeactivate = false
    target.orderFrontRegardless()
    pin.orderFrontRegardless()
    let center = NSPoint(x: pin.frame.midX, y: pin.frame.midY)
    func expectHit(_ window: NSWindow, at point: NSPoint, line: UInt = #line) async throws {
      let deadline = ContinuousClock.now + .seconds(2)
      while NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) != window.windowNumber,
        ContinuousClock.now < deadline
      {
        try await Task.sleep(for: .milliseconds(25))
      }
      XCTAssertEqual(
        NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0), window.windowNumber,
        line: line)
    }
    try await expectHit(pin, at: center)
    let menu = try XCTUnwrap(pin.contentView?.subviews.first { $0 is NSImageView }?.menu)
    menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == tr("锁定并穿透") }))
    let unlock = try XCTUnwrap(pin.childWindows?.first)
    try await expectHit(target, at: center)
    try await expectHit(unlock, at: NSPoint(x: unlock.frame.midX, y: unlock.frame.midY))
    pins.unlockAll()
    try await expectHit(pin, at: center)
  }
}

extension PinTests {
  @MainActor func testLargePinPreviewsAtScreenResolutionAndRestoresOriginalPixels() throws {
    let original = try testFrame(width: 3840, height: 2160).image
    let clip = Clip(kind: .capture, data: try Renderer.encodePNG(original))
    let board = TestBoard()
    let screen = try XCTUnwrap(NSScreen.screens.max(by: { $0.frame.width < $1.frame.width }))
    let window = try PinWindow(clip: clip, screen: screen, offset: 0, clipboard: Clipboard(board))
    defer { window.close() }
    let picture = try XCTUnwrap(
      window.contentView?.subviews.compactMap { $0 as? NSImageView }.first)
    let displayed = try XCTUnwrap(picture.image?.representations.first)
    XCTAssertLessThanOrEqual(displayed.pixelsWide, 1280)
    XCTAssertLessThanOrEqual(displayed.pixelsHigh, 720)
    let preview = try XCTUnwrap(
      picture.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    XCTAssertLessThanOrEqual(preview.width, 1280)
    XCTAssertLessThanOrEqual(preview.height, 720)
    XCTAssertEqual(window.frame.width / window.frame.height, 16.0 / 9, accuracy: 0.02)
    XCTAssertTrue(window.title.contains("3840"))
    XCTAssertEqual(try window.dragPayload().data(forType: .png), clip.data)
    window.copyPin()
    XCTAssertEqual(board.items.first?.data(forType: .png), clip.data)
    let initial = window.zoom
    window.resize(to: initial * 0.8, anchor: .zero)
    XCTAssertLessThan(window.zoom, initial)
    window.restore()
    XCTAssertEqual(window.zoom, 1, accuracy: 0.001)
    let cg = try XCTUnwrap(picture.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let restored = try XCTUnwrap(picture.image)
    let rep = try XCTUnwrap(restored.representations.first)
    let backing = picture.convertToBacking(restored.size)
    XCTAssertEqual(restored.size.width, picture.bounds.width, accuracy: 1)
    XCTAssertEqual(restored.size.height, picture.bounds.height, accuracy: 1)
    XCTAssertGreaterThanOrEqual(rep.pixelsWide, min(original.width, Int(backing.width)))
    XCTAssertGreaterThanOrEqual(rep.pixelsHigh, min(original.height, Int(backing.height)))
    XCTAssertEqual(cg.width, original.width)
    XCTAssertEqual(cg.height, original.height)
    for point in [CGPoint(x: 1919, y: 1079), CGPoint(x: 1920, y: 1080), CGPoint(x: 0, y: 2159)] {
      XCTAssertEqual(try ColorSampler.hex(cg, at: point), try ColorSampler.hex(original, at: point))
    }
    XCTAssertEqual(try window.dragPayload().data(forType: .png), clip.data)
  }
}
