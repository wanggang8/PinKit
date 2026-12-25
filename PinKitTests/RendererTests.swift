import AppKit
import XCTest

@testable import PinKit

func testFrame(width: Int = 640, height: Int = 400) throws -> FrozenDisplay {
  let c = try XCTUnwrap(Renderer.bitmap(width: width, height: height))
  c.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.7, alpha: 1))
  c.fill(CGRect(x: 0, y: 0, width: width, height: height))
  c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
  c.fill(CGRect(x: 0, y: height / 2, width: width / 2, height: height / 2))
  c.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
  c.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height / 2))
  let display = Display(id: 1, bounds: CGRect(x: 0, y: 0, width: width, height: height), scale: 1)
  return FrozenDisplay(display: display, image: try XCTUnwrap(c.makeImage()))
}

final class RendererTests: XCTestCase {
  func testExactCropAndOrientation() throws {
    let image = try testFrame(width: 200, height: 160).image
    let selection = try XCTUnwrap(Selection(CGRect(x: 85, y: 65, width: 48, height: 37)))
    let data = try Renderer.png(image, selection: selection)
    let decoded = try XCTUnwrap(NSBitmapImageRep(data: data))
    XCTAssertEqual(decoded.pixelsWide, 48)
    XCTAssertEqual(decoded.pixelsHigh, 37)
    XCTAssertGreaterThan(try XCTUnwrap(decoded.colorAt(x: 14, y: 14)?.redComponent), 0.95)
    XCTAssertGreaterThan(try XCTUnwrap(decoded.colorAt(x: 15, y: 14)?.blueComponent), 0.6)
    XCTAssertGreaterThan(try XCTUnwrap(decoded.colorAt(x: 15, y: 15)?.greenComponent), 0.95)
    XCTAssertGreaterThan(try XCTUnwrap(decoded.colorAt(x: 14, y: 15)?.blueComponent), 0.6)
  }

  @MainActor func testMosaicsBeforeAndAfterMovingAndResizingTheSelection() async throws {
    let image = try testFrame().image
    let size = CGSize(width: image.width, height: image.height)
    func mosaic(_ x: CGFloat) -> Annotation {
      Annotation(
        tool: .mosaic, ink: .red, width: 3,
        points: [CGPoint(x: x, y: 160), CGPoint(x: x + 30, y: 230)])
    }
    var selection = try XCTUnwrap(Selection(CGRect(x: 40, y: 100, width: 320, height: 180)))
    selection.add(mosaic(60))
    selection.move(by: CGPoint(x: 80, y: 0), within: size)
    selection.rect = Handle.w.resize(selection.rect, by: CGPoint(x: -60, y: 0), within: size)
    selection.add(mosaic(260))
    selection.move(by: CGPoint(x: 15, y: 0), within: size)

    var expected = try XCTUnwrap(Selection(CGRect(x: 75, y: 100, width: 380, height: 180)))
    expected.add(mosaic(155))
    expected.add(mosaic(275))
    XCTAssertEqual(
      try Renderer.png(image, selection: selection), try Renderer.png(image, selection: expected))
    let (masked, _) = try await Renderer.recognitionInput(image, selection: selection)
    for x in [90, 210] {
      XCTAssertEqual(try ColorSampler.hex(masked, at: CGPoint(x: x, y: 80)), "#000000")
    }
    XCTAssertEqual(try ColorSampler.hex(masked, at: CGPoint(x: 150, y: 80)), "#FF0000")
  }

  func testEachDrawingToolChangesImage() throws {
    let image = try testFrame().image
    let selection = try XCTUnwrap(Selection(CGRect(x: 100, y: 100, width: 420, height: 225)))
    let raw = try Renderer.png(image, selection: selection)
    for tool in [Tool.arrow, .ellipse, .rectangle, .pencil, .mosaic] {
      var marked = selection
      marked.add(
        Annotation(
          tool: tool, ink: .white, width: 4,
          points: [CGPoint(x: 145, y: 109), CGPoint(x: 424, y: 255)]))
      XCTAssertNotEqual(try Renderer.png(image, selection: marked), raw, tool.rawValue)
    }
  }

  func testTextAtLowerRightKeepsLastCharacter() throws {
    let image = try testFrame().image
    let initial = try XCTUnwrap(Selection(CGRect(x: 330, y: 50, width: 110, height: 120)))
    let render: (String) throws -> Data = { text in
      var selection = initial
      let mark = try XCTUnwrap(
        TextLayout.annotation(
          text, at: CGPoint(x: 439, y: 169),
          in: selection.rect, scale: 1, ink: .white))
      XCTAssertTrue(selection.rect.contains(ImageSpace.rectangle(mark.points[0], mark.points[1])))
      selection.add(mark)
      return try Renderer.png(image, selection: selection)
    }
    XCTAssertNotEqual(try render("这里需要改成红色"), try render("这里需要改成蓝色"))
    XCTAssertNil(
      TextLayout.annotation(
        String(repeating: "文", count: 200), at: .zero, in: initial.rect, scale: 1, ink: .blue))
  }

  @MainActor func testPrivatePasteboardRoundTrip() throws {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let image = try testFrame().image
    let selection = try XCTUnwrap(Selection(CGRect(x: 0, y: 0, width: 60, height: 40)))
    let png = try Renderer.png(image, selection: selection)
    try Clipboard(pasteboard).copy(Clip(kind: .capture, data: png))
    XCTAssertEqual(pasteboard.data(forType: .png), png)
    XCTAssertThrowsError(try Clipboard(pasteboard).copy(Clip(kind: .capture, data: Data())))
    XCTAssertEqual(pasteboard.data(forType: .png), png)
  }
}

extension RendererTests {
  func testFlattenedPNGMatchesPreviewForEveryToolAndInk() throws {
    let image = try testFrame().image
    var selection = try XCTUnwrap(Selection(CGRect(x: 32, y: 32, width: 576, height: 336)))
    for (index, tool) in [Tool.rectangle, .ellipse, .arrow, .pencil, .text, .mosaic].enumerated() {
      let start = CGPoint(x: 72 + index * 26, y: 70 + index * 13)
      let end = CGPoint(x: 526 - index * 19, y: 316 - index * 6)
      let ink = Ink.allCases[index]
      let mark: Annotation
      if tool == .text {
        mark = try XCTUnwrap(
          TextLayout.annotation("颜色 Test 👋", at: start, in: selection.rect, scale: 1, ink: ink))
      } else {
        mark = Annotation(tool: tool, ink: ink, width: 4, points: [start, end])
      }
      let previous = selection
      selection.add(mark)
      let preview = try XCTUnwrap(Renderer.bitmap(width: image.width, height: image.height))
      preview.translateBy(x: 0, y: CGFloat(image.height))
      preview.scaleBy(x: 1, y: -1)
      Renderer.draw(image, selection: previous, draft: mark, on: preview)
      let crop = try XCTUnwrap(preview.makeImage()?.cropping(to: selection.rect))
      let data = try Renderer.png(image, selection: selection)
      let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
      XCTAssertEqual(CGImageSourceGetCount(source), 1)
      let result = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
      func pixels(_ image: CGImage) throws -> Data {
        let bitmap = try XCTUnwrap(Renderer.bitmap(width: image.width, height: image.height))
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try XCTUnwrap(bitmap.data), count: bitmap.bytesPerRow * image.height)
      }
      let png = try pixels(result)
      XCTAssertEqual(try pixels(crop), png, tool.rawValue)
      XCTAssertNotEqual(data, try Renderer.png(image, selection: previous))
    }
  }
}
