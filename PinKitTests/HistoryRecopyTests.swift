import CoreGraphics
import XCTest

@testable import PinKit

extension HistoryTests {
  func testRecopyAlternatesEqualLengthPNGsWithoutReplacingPixels() async throws {
    func image(red: CGFloat) throws -> Clip {
      let context = try XCTUnwrap(Renderer.bitmap(width: 1, height: 1))
      context.setFillColor(CGColor(srgbRed: red, green: 0, blue: 0, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
      return Clip(kind: .image, data: try Renderer.encodePNG(XCTUnwrap(context.makeImage())))
    }
    let a = try image(red: 0.25)
    let b = try image(red: 0.75)
    XCTAssertEqual(a.data.count, b.data.count)
    XCTAssertNotEqual(a.data, b.data)
    let store = HistoryStore(url: nil, maxCount: 2)
    try await store.record(a)
    try await store.record(b)
    let rows = try await store.list()
    XCTAssertEqual(rows.count, 2)
    let first = try XCTUnwrap(rows.last)
    let second = try XCTUnwrap(rows.first)
    try await store.star(first)
    for (row, expected) in [(first, a), (second, b), (first, a), (first, a)] {
      let value = try await store.clip(row.id)
      XCTAssertEqual(value.data, expected.data)
      try await store.record(value)
      let updated = try await store.list()
      XCTAssertEqual(updated.count, 2)
      XCTAssertEqual(updated.first?.id, row.id)
      XCTAssertEqual(updated.first?.star, row.id == first.id)
    }
  }

  func testRecopyAfterReopenRespectsPromotionAndDeletionByAnotherStore() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let writer = HistoryStore(url: url)
    let image = try sampleClip(kind: .image)
    try await writer.record(image)
    let reader = HistoryStore(url: url)
    let original = try await reader.list()
    let row = try XCTUnwrap(original.first)
    let copy = try await reader.clip(row.id)
    try await writer.star(row)
    try await reader.record(copy)
    let refreshed = try await writer.list()
    let current = try XCTUnwrap(refreshed.first)
    XCTAssertEqual(current.id, row.id)
    XCTAssertTrue(current.star)
    XCTAssertGreaterThan(current.updated, row.updated)

    try await writer.record(Clip(kind: .capture, data: image.data))
    let promoted = try await writer.list()
    let capture = try XCTUnwrap(promoted.first)
    XCTAssertEqual(capture.kind, .capture)
    try await reader.record(copy, allowCaptures: false)
    let hidden = try await reader.list()
    XCTAssertEqual(hidden.first?.updated, capture.updated)

    _ = try await writer.remove(capture)
    try await reader.record(copy)
    let saved = try await writer.list()
    XCTAssertEqual(saved.count, 1)
    let replacement = try XCTUnwrap(saved.first)
    XCTAssertNotEqual(replacement.id, row.id)
    XCTAssertEqual(replacement.kind, .image)
    XCTAssertFalse(replacement.star)
  }
}
