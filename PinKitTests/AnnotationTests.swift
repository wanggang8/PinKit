import AppKit
import Carbon.HIToolbox
import XCTest

@testable import PinKit

@MainActor final class AnnotationTests: XCTestCase {
  private func gesture(
    _ view: CaptureView, from start: CGPoint, to end: CGPoint? = nil, clicks: Int = 1
  ) throws {
    func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
          windowNumber: try XCTUnwrap(view.window).windowNumber, context: nil, eventNumber: 0,
          clickCount: clicks, pressure: 1))
    }
    view.mouseDown(with: try event(.leftMouseDown, start))
    if let end { view.mouseDragged(with: try event(.leftMouseDragged, end)) }
    view.mouseUp(with: try event(.leftMouseUp, end ?? start))
  }

  func testMoveArrowWithoutMovingTextThenEditText() throws {
    let panel = try CapturePanel(frame: testFrame())
    defer { panel.close() }
    let view = panel.canvas
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    try gesture(view, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 510, y: 310))
    bar.send(.tool(.arrow))
    try gesture(view, from: CGPoint(x: 70, y: 80), to: CGPoint(x: 150, y: 80))
    bar.send(.tool(.text))
    try gesture(view, from: CGPoint(x: 200, y: 150))
    func enter(_ text: String) throws {
      let field = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
      field.stringValue = text
      XCTAssertTrue(
        view.control(
          field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
    }
    try enter("Hello")
    let initial = try XCTUnwrap(view.editor.selection)
    let png = try Renderer.png(view.frameImage.image, selection: initial)
    bar.send(.tool(.move))
    try gesture(view, from: CGPoint(x: 110, y: 80), to: CGPoint(x: 130, y: 120))
    let moved = try XCTUnwrap(view.editor.selection)
    XCTAssertEqual(moved.rect, initial.rect)
    XCTAssertEqual(moved.marks[0].offset, CGPoint(x: 20, y: 40))
    XCTAssertEqual(moved.marks[1], initial.marks[1])
    bar.send(.undo)
    XCTAssertEqual(
      try Renderer.png(view.frameImage.image, selection: XCTUnwrap(view.editor.selection)), png)
    bar.send(.redo)
    try gesture(view, from: CGPoint(x: 170, y: 120))
    try gesture(view, from: CGPoint(x: 170, y: 120), to: CGPoint(x: 195, y: 156))
    let arrow = try XCTUnwrap(view.editor.selection?.marks[0])
    XCTAssertEqual((arrow.points.last?.x ?? 0) + arrow.offset.x, 195)
    bar.send(.ink(.green))
    XCTAssertEqual(view.editor.selection?.marks[0].ink, .green)
    try gesture(view, from: CGPoint(x: 215, y: 159), clicks: 2)
    try enter("Changed")
    XCTAssertEqual(view.editor.selection?.marks.count, 2)
    XCTAssertEqual(view.editor.selection?.marks[1].text, "Changed")
    try gesture(view, from: CGPoint(x: 215, y: 159))
    let styles = bar.editMenu(for: .text)
    let sizes = try XCTUnwrap(styles.items.first { $0.title == tr("字号") }?.submenu)
    let sizeIndex = try XCTUnwrap(sizes.items.firstIndex { $0.title == "24" })
    sizes.performActionForItem(at: sizeIndex)
    XCTAssertEqual(view.editor.selection?.marks[1].width, 24)
    let key = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Delete)))
    view.keyDown(with: key)
    XCTAssertEqual(view.editor.selection?.marks.count, 1)
    bar.send(.undo)
    XCTAssertEqual(view.editor.selection?.marks.last?.text, "Changed")
  }
}

extension AnnotationTests {
  func testOpaqueMaskAfterResizingAndOverlappingMosaic() async throws {
    let panel = try CapturePanel(frame: testFrame())
    defer { panel.close() }
    let view = panel.canvas
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    try gesture(view, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 540, y: 340))
    bar.send(.tool(.solid))
    bar.send(.ink(.black))
    try gesture(view, from: CGPoint(x: 90, y: 90), to: CGPoint(x: 145, y: 145))
    bar.send(.tool(.move))
    try gesture(view, from: CGPoint(x: 115, y: 115))
    try gesture(view, from: CGPoint(x: 145, y: 145), to: CGPoint(x: 180, y: 180))
    bar.send(.tool(.mosaic))
    try gesture(view, from: CGPoint(x: 60, y: 60), to: CGPoint(x: 190, y: 190))
    let marked = try XCTUnwrap(view.editor.selection)
    let png = try Renderer.png(view.frameImage.image, selection: marked)
    let result = try Clip(kind: .capture, data: png).image()
    let (input, _) = try await Renderer.recognitionInput(view.frameImage.image, selection: marked)
    for p in [CGPoint(x: 70, y: 70), CGPoint(x: 159, y: 159)] {
      XCTAssertEqual(try ColorSampler.hex(result, at: p), "#192032")
      XCTAssertEqual(try ColorSampler.hex(input, at: p), "#000000")
    }
    XCTAssertEqual(try ColorSampler.hex(input, at: CGPoint(x: 5, y: 5)), "#FF0000")
    XCTAssertEqual(marked.annotation(at: CGPoint(x: 115, y: 115), tolerance: 5), 0)
  }

  func testNumbersHighlightAndGuardedDoubleClick() throws {
    let panel = try CapturePanel(frame: testFrame())
    defer { panel.close() }
    let view = panel.canvas
    var copies = 0
    view.onOutput = { _, _ in copies += 1 }
    let bar = try XCTUnwrap(view.toolbar.controls as? CaptureBar)
    try gesture(view, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 510, y: 300))
    try gesture(view, from: CGPoint(x: 240, y: 90), clicks: 2)
    XCTAssertEqual(copies, 1)
    bar.send(.tool(.number))
    try gesture(view, from: CGPoint(x: 75, y: 55))
    try gesture(view, from: CGPoint(x: 120, y: 55))
    XCTAssertEqual(view.editor.selection?.marks.map(\.text), ["1", "2"])
    bar.send(.tool(.highlight))
    bar.send(.ink(.yellow))
    try gesture(view, from: CGPoint(x: 70, y: 125), to: CGPoint(x: 150, y: 125))
    bar.send(.tool(.move))
    try gesture(view, from: CGPoint(x: 105, y: 125))
    bar.send(.size(24))
    let state = try XCTUnwrap(view.editor.selection)
    XCTAssertEqual(state.marks.last?.width, 24)
    let png = try Renderer.png(view.frameImage.image, selection: state)
    let result = try Clip(kind: .capture, data: png).image()
    let sample = try ColorSampler.hex(result, at: CGPoint(x: 80, y: 105))
    XCTAssertNotEqual(sample, "#FF0000")
    XCTAssertNotEqual(sample, "#FFCC38")
    try gesture(view, from: CGPoint(x: 240, y: 95), clicks: 2)
    XCTAssertEqual(copies, 1)
    try gesture(view, from: CGPoint(x: 536, y: 230), to: CGPoint(x: 590, y: 270))
    XCTAssertEqual(view.editor.selection, state)
  }

  func testEditingMovedShapeAfterTranslatingRegion() throws {
    var state = try XCTUnwrap(Selection(CGRect(x: 50, y: 20, width: 350, height: 220)))
    state.add(
      Annotation(
        tool: .rectangle, ink: .blue, width: 4,
        points: [CGPoint(x: 60, y: 50), CGPoint(x: 120, y: 90)]))
    state.move(by: CGPoint(x: 80, y: 40), within: CGSize(width: 700, height: 400))
    var mark = state.marks[0]
    mark.drag(.corner(.nw), by: CGPoint(x: 10, y: 15), in: state.rect)
    state.replace(0, with: mark)
    XCTAssertEqual(state.marks[0].bounds, CGRect(x: 150, y: 105, width: 50, height: 25))
    XCTAssertEqual(state.annotation(at: CGPoint(x: 170, y: 105), tolerance: 4), 0)
    XCTAssertNil(state.annotation(at: CGPoint(x: 170, y: 116), tolerance: 4))
  }
}
