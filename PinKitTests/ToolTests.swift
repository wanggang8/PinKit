import AppKit
import SwiftUI
import XCTest

@testable import PinKit

@MainActor final class ToolTests: XCTestCase {
  func testFormattingPreservesTokensAndDrafts() async throws {
    let json = #"{"a":123456789012345678901,"a":1.0200e+2,"t":["\u00e9","a, \"b",{},[]]}"#
    let formatted = try JSONFormatter.format(json)
    XCTAssertEqual(
      formatted,
      #"""
      {
        "a": 123456789012345678901,
        "a": 1.0200e+2,
        "t": [
          "\u00e9",
          "a, \"b",
          {},
          []
        ]
      }
      """#)
    XCTAssertThrowsError(try JSONFormatter.format("[1,]"))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let tools = TextTools(Clipboard(board))
    tools.content = json
    let applied1 = await tools.apply(format: true, copy: true)
    XCTAssertTrue(applied1)
    XCTAssertEqual(board.string(forType: .string), formatted)
    tools.content = "{bad"
    let applied2 = await tools.apply(format: true, copy: true)
    XCTAssertFalse(applied2)
    XCTAssertEqual(board.string(forType: .string), formatted)
    let applied3 = await tools.apply(format: false, copy: true)
    XCTAssertTrue(applied3)
    XCTAssertEqual(board.string(forType: .string), "{bad")
    tools.editingJSON = false
    tools.content = "校对结果"
    tools.editingJSON = true
    XCTAssertEqual(tools.content, "{bad")
    XCTAssertEqual(tools.result, "校对结果")
  }

  func testColorSampling() throws {
    let image = try testFrame().image
    XCTAssertEqual(try ColorSampler.hex(image, at: .zero), "#FF0000")
    XCTAssertEqual(try ColorSampler.hex(image, at: CGPoint(x: 320, y: 200)), "#00FF00")
    XCTAssertEqual(try ColorSampler.hex(image, at: CGPoint(x: 639, y: 0)), "#1A4DB3")
    XCTAssertEqual(try ColorSampler.hex(image, at: CGPoint(x: 0, y: 399)), "#1A4DB3")
    XCTAssertEqual(try ColorSampler.hex(image, at: CGPoint(x: -1, y: 75)), "#FF0000")
    XCTAssertEqual(try ColorSampler.hex(image, at: CGPoint(x: 640, y: 400)), "#00FF00")
  }

  static func recognitionCard() throws -> CGImage {
    let ctx = try XCTUnwrap(Renderer.bitmap(width: 780, height: 180))
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: 780, height: 180))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    ("PIN KIT 2026" as NSString).draw(
      at: CGPoint(x: 45, y: 45),
      withAttributes: [.font: NSFont.systemFont(ofSize: 70), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    return try XCTUnwrap(ctx.makeImage())
  }

  func testRecognitionWithSyntheticText() async throws {
    let image = try Self.recognitionCard()
    let text = try await TextRecognizer().recognize(
      image, rect: CGRect(x: 0, y: 0, width: 780, height: 180))
    XCTAssertTrue(text.contains("2026"), text)
    let clip = Clip(kind: .image, data: try Renderer.encodePNG(image))
    let fromPNG = try await TextRecognizer().recognize(clip)
    XCTAssertEqual(fromPNG, text)
    do {
      _ = try await TextRecognizer().recognize(Clip(kind: .image, data: Data([0])))
      XCTFail("Invalid image accepted")
    } catch CaptureError.render {}
  }

  func testHistoryWindowAndToolRendering() async throws {
    let board = NSPasteboard.withUniqueName()
    let store = HistoryStore(url: nil)
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let history = HistoryService(defaults: defaults, clipboard: Clipboard(board), store: store)
    defer {
      history.stop()
      board.releaseGlobally()
      defaults.removePersistentDomain(forName: id)
    }
    history.policy.captures = true
    history.policy.copies = true
    try await store.record(.text("修改后可以交付了。"))
    try await store.record(try sampleClip())
    let pins = PinBoard(clipboard: history.clipboard)
    let panel = HistoryWindow(history: history, pins: pins)
    let model = panel.model
    await model.load()
    XCTAssertEqual(model.results.count, 2)
    let view = try XCTUnwrap(panel.contentView)
    view.layoutSubtreeIfNeeded()
    XCTAssertGreaterThan(view.bounds.width, 600)
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let shot = XCTAttachment(
      data: try XCTUnwrap(rep.representation(using: .png, properties: [:])),
      uniformTypeIdentifier: "public.png")
    shot.name = "History"
    shot.lifetime = .keepAlways
    add(shot)
    panel.close()
    let editor = TextToolPanel(tools: TextTools(history.clipboard))
    XCTAssertGreaterThan(editor.frame.width, 490)
    editor.close()
    XCTAssertNil(editor.contentViewController)
  }
}

extension ToolTests {
  func testUnicodeEscapesAndFragmentsNeverChangeStrings() throws {
    for scalar in ["true", "false", "null", "-2.1000e-8", #""a, { } \" 🐈""#] {
      XCTAssertEqual(try JSONFormatter.format("  " + scalar + "\n"), scalar)
    }
    for invalid in ["", "  ", "[,]", "[1, ]", "{\"a\":42,}", "{broken", "undefined"] {
      XCTAssertThrowsError(try JSONFormatter.format(invalid), invalid)
    }
  }
}
