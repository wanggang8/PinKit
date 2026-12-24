import AppKit

@MainActor
enum StatusIcon {
  static func make() -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
      // The app icon's four corners and pointer, redrawn for a monochrome menu bar.
      NSColor.black.set()
      let corners = NSBezierPath()
      corners.lineWidth = 1.65
      corners.lineCapStyle = .round
      for (x, y) in [(1.0, 1.0), (-1, 1), (1, -1), (-1, -1)] {
        func point(_ u: CGFloat, _ v: CGFloat) -> NSPoint {
          NSPoint(x: 9 + x * u, y: 9 + y * v)
        }
        corners.move(to: point(3, 7.5))
        corners.line(to: point(5, 7.5))
        corners.curve(
          to: point(7.5, 5), controlPoint1: point(6.4, 7.5), controlPoint2: point(7.5, 6.4))
        corners.line(to: point(7.5, 3))
      }
      corners.stroke()
      let arrow = NSBezierPath()
      arrow.move(to: NSPoint(x: 5.2, y: 5.2))
      arrow.line(to: NSPoint(x: 13.4, y: 8.5))
      arrow.line(to: NSPoint(x: 9.9, y: 9.9))
      arrow.line(to: NSPoint(x: 8.5, y: 13.4))
      arrow.close()
      arrow.lineWidth = 0.8
      arrow.lineJoinStyle = .round
      arrow.fill()
      arrow.stroke()
      return true
    }
    image.isTemplate = true
    return image
  }
}
