import XCTest

@testable import PinKit

final class EditorTests: XCTestCase {
  let pixels = CGSize(width: 2880, height: 1800)
  let initial = Selection(CGRect(x: 10, y: 20, width: 70, height: 60))!
  let arrow = Annotation(
    tool: .arrow, ink: .red, width: 4, points: [CGPoint(x: 26, y: 34), CGPoint(x: 50, y: 60)])

  func testPixelMappingOnLeftDisplayAndFractionalEdges() {
    let bounds = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    let space = ImageSpace(pixels: pixels, bounds: bounds)
    let start = space.pixel(CGPoint(x: -1400, y: 50))
    let end = space.pixel(CGPoint(x: -1300, y: 100))
    XCTAssertEqual(ImageSpace.rectangle(start, end), CGRect(x: 80, y: 100, width: 200, height: 100))
    let a = space.pixel(CGPoint(x: -1439.75, y: 0.25))
    let b = space.pixel(CGPoint(x: -1429.25, y: 5.25))
    XCTAssertEqual(ImageSpace.rectangle(b, a).integral, CGRect(x: 0, y: 0, width: 22, height: 11))
    XCTAssertNil(Selection(ImageSpace.rectangle(a, b)))
  }

  func testFitAfterDisplayChange() {
    let space = ImageSpace(pixels: pixels, bounds: CGRect(x: 0, y: 0, width: 720, height: 900))
    XCTAssertEqual(space.viewport, CGRect(x: 0, y: 225, width: 720, height: 450))
    XCTAssertEqual(space.pixel(CGPoint(x: 720, y: 800)), CGPoint(x: 2880, y: 1800))
    XCTAssertEqual(space.pixel(CGPoint(x: 128, y: 227)), CGPoint(x: 512, y: 8))
  }

  func testHandlesClampWithinDisplay() {
    for handle in Handle.allCases {
      let rect = initial.rect
      XCTAssertEqual(Handle.hit(handle.point(in: rect), in: rect), handle)
      for delta in [-5000.0, 5000.0] {
        let result = handle.resize(rect, by: CGPoint(x: delta, y: delta), within: pixels)
        XCTAssertTrue(CGRect(origin: .zero, size: pixels).contains(result))
        XCTAssertGreaterThanOrEqual(min(result.width, result.height), 24)
      }
    }
  }

  func testMoveClampsMarksWithSelection() {
    var selection = initial
    selection.marks.append(arrow)
    selection.move(by: CGPoint(x: -20, y: 130), within: pixels)
    XCTAssertEqual(selection.rect.origin, CGPoint(x: 0, y: 150))
    XCTAssertEqual(selection.marks[0].offset, CGPoint(x: -10, y: 130))
  }

  func testUndoAndRedoAcrossReplacement() {
    var editor = Editor()
    editor.commit(initial)
    var a = initial
    a.marks.append(arrow)
    editor.commit(a)
    var b = Selection(CGRect(x: 200, y: 200, width: 100, height: 100))!
    editor.commit(b)
    b.marks.append(
      Annotation(
        tool: .ellipse, ink: .yellow, width: 6,
        points: [.init(x: 208, y: 208), .init(x: 235, y: 236)]))
    editor.commit(b)
    editor.undo()
    editor.undo()
    XCTAssertEqual(editor.selection, a)
    editor.redo()
    editor.redo()
    XCTAssertEqual(editor.selection, b)
    editor.undo()
    editor.commit(initial)
    XCTAssertFalse(editor.canRedo)
  }
}
