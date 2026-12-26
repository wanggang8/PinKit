import CoreGraphics
import XCTest

@testable import PinKit

@MainActor final class ScrollCompatibilityTests: XCTestCase {
  private func frame(offset: Int, sidebar: Int, phase: Int, repeated: Bool = false) throws
    -> CGImage
  {
    let c = try XCTUnwrap(Renderer.bitmap(width: 320, height: 300))
    for i in 0..<300 {
      let y = repeated ? (offset + i) % 10 : offset + i
      c.setFillColor(
        CGColor(
          srgbRed: CGFloat(y % 183) / 183,
          green: CGFloat(y % 233) / 233, blue: CGFloat(y % 83) / 83, alpha: 1))
      c.fill(CGRect(x: 0, y: 299 - i, width: 320, height: 1))
    }
    if sidebar != 0 {
      c.setFillColor(CGColor(gray: phase.isMultiple(of: 2) ? 0.1 : 0.8, alpha: 1))
      c.fill(CGRect(x: sidebar > 0 ? 320 - sidebar : 0, y: 0, width: abs(sidebar), height: 300))
    }
    return try XCTUnwrap(c.makeImage())
  }

  func testChangingGutterIsNotMotionAndDoesNotBreakScrolling() async throws {
    for side in [48, -48] {
      let s = ScrollStitcher()
      _ = try await s.append(frame(offset: 0, sidebar: side, phase: 0))
      let still = try await s.append(frame(offset: 0, sidebar: side, phase: 1))
      XCTAssertNil(still)
      for (i, offset) in [80, 190, 265].enumerated() {
        let p = try await s.append(frame(offset: offset, sidebar: side, phase: i + 1))
        XCTAssertEqual(p?.height, offset + 300)
      }
      let image = try await s.finish()
      XCTAssertEqual(image.height, 565)
      for offset in [0, 80, 190, 265] {
        let source = try frame(offset: offset, sidebar: side, phase: 0)
        for y in [15, 149, 299] {
          XCTAssertEqual(
            try ColorSampler.hex(image, at: CGPoint(x: 150, y: offset + y)),
            try ColorSampler.hex(source, at: CGPoint(x: 150, y: y)))
        }
      }
    }
  }

  func testDynamicMarginsCannotConfirmRepeatedOrReplacedBody() async throws {
    for (side, repeated) in [(48, true), (145, false)] {
      let s = ScrollStitcher()
      _ = try await s.append(frame(offset: 0, sidebar: side, phase: 0, repeated: repeated))
      let p = try await s.append(frame(offset: 57, sidebar: side, phase: 1, repeated: repeated))
      XCTAssertEqual(p?.status, .tooFast)
      let image = try await s.finish()
      XCTAssertEqual(image.height, 300)
    }
  }
}

extension ScrollCompatibilityTests {
  func testManualJoinRequiresConfirmationAndHonorsDirectionAndPixels() async throws {
    for up in [false, true] {
      let stitcher = ScrollStitcher()
      let start = up ? 257 : 0
      let end = up ? 0 : 257
      let a = try frame(offset: start, sidebar: 0, phase: 0)
      let b = try frame(offset: end, sidebar: 0, phase: 0)
      _ = try await stitcher.append(a)
      let failed = try await stitcher.append(b)
      XCTAssertEqual(failed?.status, .tooFast)
      let snapshot = await stitcher.adjustment()
      var join = try XCTUnwrap(snapshot)
      XCTAssertTrue(join.canReverse)
      join.upward = up
      join.overlap = 43
      XCTAssertEqual(join.cut, up ? 257 : 43)
      let result = try await stitcher.accept(join)
      XCTAssertEqual(result.height, 557)
      XCTAssertEqual(result.status, up ? .up : .down)
      do {
        _ = try await stitcher.accept(join)
        XCTFail("the same frame must not be inserted twice")
      } catch CaptureError.render {}
      let image = try await stitcher.finish()
      let reference = try frame(offset: up ? 0 : 257, sidebar: 0, phase: 0)
      for y in 0..<300 {
        XCTAssertEqual(
          try ColorSampler.hex(image, at: CGPoint(x: 20, y: (up ? 0 : 257) + y)),
          try ColorSampler.hex(reference, at: CGPoint(x: 20, y: y)))
      }
    }
  }

  func testRecoveryRejectsStaleFramesAndKeepsPreviousResultAtLimit() async throws {
    let stitcher = ScrollStitcher(pixelLimit: 320 * 520)
    _ = try await stitcher.append(frame(offset: 0, sidebar: 0, phase: 0))
    _ = try await stitcher.append(frame(offset: 90, sidebar: 0, phase: 0))
    _ = try await stitcher.append(frame(offset: 390, sidebar: 0, phase: 0))
    let first = await stitcher.adjustment()
    var stale = try XCTUnwrap(first)
    XCTAssertFalse(stale.canReverse)
    stale.upward = true
    do {
      _ = try await stitcher.accept(stale)
      XCTFail("direction changed")
    } catch CaptureError.render {}
    stale.upward = false
    _ = try await stitcher.append(frame(offset: 395, sidebar: 0, phase: 0))
    do {
      _ = try await stitcher.accept(stale)
      XCTFail("stale screen accepted")
    } catch CaptureError.render {}
    let current = await stitcher.adjustment()
    var join = try XCTUnwrap(current)
    join.overlap = 0
    let result = try await stitcher.accept(join)
    XCTAssertEqual(result.status, .limit)
    let finished = try await stitcher.finish()
    XCTAssertEqual(finished.height, 390)
  }

  func testBackingOutOfManualJoinDoesNotChangeImage() async throws {
    let s = ScrollStitcher()
    _ = try await s.append(frame(offset: 0, sidebar: 0, phase: 0))
    _ = try await s.append(frame(offset: 275, sidebar: 0, phase: 0))
    let join = await s.adjustment()
    XCTAssertNotNil(join)
    let accepted = try await s.append(frame(offset: 140, sidebar: 0, phase: 0))
    XCTAssertEqual(accepted?.height, 440)
    let cleared = await s.adjustment()
    XCTAssertNil(cleared)
  }
}

extension ScrollCompatibilityTests {
  func testSharedWindowUsesLocalPixelsOnDifferentScaleDisplays() throws {
    let spanning = CGRect(x: -180, y: 125, width: 540, height: 210)
    for (bounds, scale, expected) in [
      (
        CGRect(x: -1920, y: -75, width: 1920, height: 1080), 1.0,
        CGRect(x: 1740, y: 200, width: 180, height: 210)
      ),
      (
        CGRect(x: 0, y: 0, width: 1512, height: 982), 2.0,
        CGRect(x: 0, y: 125, width: 360, height: 210)
      ),
    ] {
      let pixels = CGSize(width: bounds.width * scale, height: bounds.height * scale)
      let regions = FrozenDisplay.regions([spanning], screen: bounds, pixels: pixels)
      let rect = try XCTUnwrap(regions.first)
      XCTAssertEqual(ScrollCapture.sourceRect(pixels: rect, scale: scale), expected)
      let display = Display(id: 1, bounds: bounds, scale: scale)
      let last = LastArea(display: display, size: pixels, rect: rect)
      let changed = Display(id: 1, bounds: bounds, scale: scale == 1 ? 2 : 1)
      let image = try testFrame(width: Int(pixels.width), height: Int(pixels.height)).image
      XCTAssertEqual(last.selection(in: FrozenDisplay(display: display, image: image))?.rect, rect)
      XCTAssertNil(last.selection(in: FrozenDisplay(display: changed, image: image)))
    }
  }
}

extension ScrollCompatibilityTests {
  private func changedFrame(offset: Int, rows: Range<Int>, columns: Range<Int>, difference: Int)
    throws -> CGImage
  {
    let c = try XCTUnwrap(Renderer.bitmap(width: 320, height: 300))
    c.draw(
      try frame(offset: offset, sidebar: 0, phase: 0),
      in: CGRect(x: 0, y: 0, width: 320, height: 300))
    let p = try XCTUnwrap(c.data).assumingMemoryBound(to: UInt8.self)
    for y in rows {
      for x in columns {
        let i = y * c.bytesPerRow + x * 4
        p[i] = UInt8(Int(p[i]) + (p[i] > 127 ? -difference : difference))
      }
    }
    return try XCTUnwrap(c.makeImage())
  }

  func testSmallStationaryRepaintDoesNotInterruptNextScroll() async throws {
    let s = ScrollStitcher()
    _ = try await s.append(frame(offset: 0, sidebar: 0, phase: 0))
    _ = try await s.append(frame(offset: 90, sidebar: 0, phase: 0))
    let repaint = try await s.append(
      changedFrame(offset: 90, rows: 130..<142, columns: 140..<150, difference: 90))
    XCTAssertNil(repaint)
    let pending = await s.adjustment()
    XCTAssertNil(pending)
    let next = try await s.append(frame(offset: 180, sidebar: 0, phase: 0))
    XCTAssertEqual(next?.height, 480)
  }

  func testChatEdgeRedrawRespectsBothOverlapAndAmountOfChange() async throws {
    for up in [false, true] {
      for (span, difference, valid) in [(12, 14, true), (12, 90, false), (300, 14, false)] {
        let s = ScrollStitcher()
        _ = try await s.append(frame(offset: up ? 130 : 0, sidebar: 0, phase: 0))
        let start = up ? 130 : 0
        let left = (320 - span) / 2
        let next = try await s.append(
          changedFrame(
            offset: up ? 0 : 130, rows: start..<(start + 33), columns: left..<(left + span),
            difference: difference))
        XCTAssertEqual(next?.status, valid ? (up ? .up : .down) : .tooFast)
        let output = try await s.finish()
        XCTAssertEqual(output.height, valid ? 430 : 300)
      }
    }
  }
}

extension ScrollCompatibilityTests {
  func testCompactRedrawIsIdleButReplacingASectionNeedsAlignment() async throws {
    for (span, shouldPause) in [(24, false), (140, true)] {
      let s = ScrollStitcher()
      _ = try await s.append(frame(offset: 0, sidebar: 0, phase: 0))
      let same = try changedFrame(
        offset: 0, rows: 32..<58, columns: 80..<(80 + span), difference: 90)
      let p = try await s.append(same)
      if shouldPause {
        XCTAssertEqual(p?.status, .tooFast)
      } else {
        XCTAssertNil(p)
      }
      let output = try await s.finish()
      XCTAssertEqual(output.height, 300)
    }
  }

  func testPartialBadgeDoesNotHideMovingContentOnTheOtherSide() async throws {
    let s = ScrollStitcher()
    for offset in [0, 90] {
      let base = try frame(offset: offset, sidebar: 0, phase: 0)
      let c = try XCTUnwrap(Renderer.bitmap(width: 320, height: 300))
      c.draw(base, in: CGRect(x: 0, y: 0, width: 320, height: 300))
      c.setFillColor(CGColor(gray: 0.34, alpha: 1))
      c.fill(CGRect(x: 56, y: 0, width: 264, height: 12))
      if offset > 0 { c.fill(CGRect(x: 280, y: 215, width: 32, height: 14)) }
      let p = try await s.append(XCTUnwrap(c.makeImage()))
      XCTAssertEqual(p?.height, offset + 300)
    }
    let image = try await s.finish()
    let original = try frame(offset: 90, sidebar: 0, phase: 0)
    for y in 0..<90 {
      XCTAssertEqual(
        try ColorSampler.hex(image, at: CGPoint(x: 25, y: 300 + y)),
        try ColorSampler.hex(original, at: CGPoint(x: 25, y: 210 + y)))
    }
  }

  func testDuplicateBadgeIsNotAScrollButMovingSparseContentIs() async throws {
    func badges(_ starts: [Int], fixedBars: Bool) throws -> CGImage {
      let c = try XCTUnwrap(Renderer.bitmap(width: 160, height: 300))
      c.setFillColor(CGColor(gray: 1, alpha: 1))
      c.fill(CGRect(x: 0, y: 0, width: 160, height: 300))
      if fixedBars {
        c.setFillColor(CGColor(gray: 0.25, alpha: 1))
        c.fill(CGRect(x: 0, y: 190, width: 160, height: 110))
        c.fill(CGRect(x: 0, y: 0, width: 160, height: 10))
      }
      for start in starts {
        for i in 0..<24 {
          let redraw = start == 255 && starts.count > 1 ? 1.0 / 255 : 0
          c.setFillColor(CGColor(gray: CGFloat(i) / 30 + redraw, alpha: 1))
          c.fill(CGRect(x: 70, y: 299 - start - i, width: 7, height: 1))
        }
      }
      return try XCTUnwrap(c.makeImage())
    }

    let still = ScrollStitcher()
    _ = try await still.append(badges([255], fixedBars: true))
    let duplicate = try await still.append(badges([180, 255], fixedBars: true))
    XCTAssertNil(duplicate)
    let result = try await still.finish()
    XCTAssertEqual(result.height, 300)

    let moving = ScrollStitcher()
    _ = try await moving.append(badges([160], fixedBars: false))
    let shift = try await moving.append(badges([85], fixedBars: false))
    XCTAssertEqual(shift?.height, 375)
  }
}
