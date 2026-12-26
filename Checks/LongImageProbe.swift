import CoreGraphics
import Foundation

@main struct LongImageProbe {
  enum Failure: Error { case setup, join, output }

  static let width = 1440
  static let height = 1440
  static let step = 384
  static let count = 48
  static let sidebar = 180

  static func frame(index: Int) throws -> CGImage {
    guard let context = Renderer.bitmap(width: width, height: height),
      let data = context.data
    else { throw Failure.setup }
    for y in 0..<height {
      let line = data.advanced(by: y * context.bytesPerRow).assumingMemoryBound(to: UInt32.self)
      let source = UInt32(index * step + y)
      for x in 0..<(width - sidebar) {
        line[x] = 0xff00_0000 | ((source &* 0x9e37 &+ UInt32(x)) & 0x00ff_ffff)
      }
      for x in (width - sidebar)..<width {
        line[x] = index.isMultiple(of: 2) ? 0xff00_00ff : 0xff00_ff00
      }
    }
    guard let image = context.makeImage() else { throw Failure.setup }
    return image
  }

  static func main() async throws {
    let stitcher = ScrollStitcher()
    for i in 0..<count {
      let next = try autoreleasepool { try frame(index: i) }
      guard let p = try await stitcher.append(next), p.height == height + i * step else {
        throw Failure.join
      }
    }
    let result = try await stitcher.finish()
    guard result.width == width, result.height == height + (count - 1) * step else {
      throw Failure.output
    }
    for i in 0..<count {
      try autoreleasepool {
        let h = i == 0 ? height : step
        let top = i == 0 ? 0 : height - step
        let area = CGRect(x: 0, y: top, width: width, height: h)
        guard let expected = try frame(index: i).cropping(to: area),
          let actual = result.cropping(to: area.offsetBy(dx: 0, dy: CGFloat(i * step))),
          let a = Renderer.bitmap(width: width, height: h),
          let b = Renderer.bitmap(width: width, height: h),
          let lhs = a.data, let rhs = b.data, a.bytesPerRow == b.bytesPerRow
        else { throw Failure.setup }
        let rect = CGRect(origin: .zero, size: area.size)
        a.draw(expected, in: rect)
        b.draw(actual, in: rect)
        guard memcmp(lhs, rhs, h * a.bytesPerRow) == 0 else { throw Failure.output }
      }
    }
    print("Verified", count, "frames and all output pixels", result.width, result.height)
  }
}
