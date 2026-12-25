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
    let db = HistoryStore(url: nil)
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
    let original = try sampleClip(width: 920)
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
