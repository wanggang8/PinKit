import AppKit

struct LastArea {
  let display: Display
  let size: CGSize
  let rect: CGRect

  func selection(in frame: FrozenDisplay) -> Selection? {
    guard display == frame.display, size == frame.pixelSize,
      CGRect(origin: .zero, size: size).contains(rect)
    else { return nil }
    return Selection(rect)
  }
}

extension FrozenDisplay {
  var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }

  func window(at pixel: CGPoint) -> Selection? {
    windows.first(where: { $0.contains(pixel) }).flatMap(Selection.init)
  }

  static func regions(_ frames: [CGRect], screen: CGRect, pixels: CGSize) -> [CGRect] {
    frames.compactMap { frame in
      let hit = frame.intersection(screen)
      guard !hit.isEmpty, !hit.isNull else { return nil }
      let rect = hit.offsetBy(dx: -screen.minX, dy: -screen.minY)
        .applying(
          CGAffineTransform(scaleX: pixels.width / screen.width, y: pixels.height / screen.height)
        )
        .integral.intersection(CGRect(origin: .zero, size: pixels))
      return Selection(rect)?.rect
    }
  }
}

enum ColorFormat: String, CaseIterable {
  case hex = "HEX"
  case rgb = "RGB"
  case hsl = "HSL"

  func string(red: UInt8, green: UInt8, blue: UInt8) -> String {
    switch self {
    case .hex: return String(format: "#%02X%02X%02X", red, green, blue)
    case .rgb: return "rgb(\(red), \(green), \(blue))"
    case .hsl:
      let r = Double(red) / 255
      let g = Double(green) / 255
      let b = Double(blue) / 255
      let hi = max(r, g, b)
      let lo = min(r, g, b)
      let d = hi - lo
      let light = (hi + lo) / 2
      let saturation = d == 0 ? 0 : d / (1 - abs(2 * light - 1))
      var hue = 0.0
      if d > 0 {
        if hi == r {
          hue = (g - b) / d
        } else if hi == g {
          hue = (b - r) / d + 2
        } else {
          hue = (r - g) / d + 4
        }
      }
      return
        "hsl(\((Int((hue * 60).rounded()) + 360) % 360), \(Int((saturation * 100).rounded()))%, \(Int((light * 100).rounded()))%)"
    }
  }
}

struct PixelLoupe {
  static func frame(at p: CGPoint, in area: CGRect) -> CGRect {
    let side: CGFloat = 107
    let x = p.x + 18 + side <= area.maxX ? p.x + 18 : p.x - side - 18
    let y = p.y + 18 + side <= area.maxY ? p.y + 18 : p.y - side - 18
    return CGRect(x: max(area.minX, x), y: max(area.minY, y), width: side, height: side).integral
  }

  static func draw(image: CGImage, at pixel: CGPoint, frame: CGRect, on c: CGContext) {
    let center = CGPoint(
      x: min(CGFloat(image.width - 1), max(0, floor(pixel.x))),
      y: min(CGFloat(image.height - 1), max(0, floor(pixel.y))))
    let tile = CGRect(x: center.x - 5, y: center.y - 5, width: 11, height: 11)
    let visible = tile.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let crop = image.cropping(to: visible) else { return }
    c.saveGState()
    defer { c.restoreGState() }
    let path = CGPath(roundedRect: frame, cornerWidth: 12, cornerHeight: 12, transform: nil)
    c.addPath(path)
    c.setFillColor(NSColor(white: 0.11, alpha: 1).cgColor)
    c.setStrokeColor(NSColor.white.cgColor)
    c.drawPath(using: .fillStroke)
    let cell: CGFloat = 9
    let origin = CGPoint(x: frame.minX + 4, y: frame.minY + 4)
    c.interpolationQuality = .none
    Renderer.drawImage(
      crop,
      in: CGRect(
        x: origin.x + (visible.minX - tile.minX) * cell,
        y: origin.y + (visible.minY - tile.minY) * cell, width: visible.width * cell,
        height: visible.height * cell), on: c)
    let box = CGRect(x: origin.x + 5 * cell, y: origin.y + 5 * cell, width: cell, height: cell)
    c.setStrokeColor(NSColor.black.cgColor)
    c.stroke(box, width: 3)
    c.setStrokeColor(NSColor.white.cgColor)
    c.stroke(box, width: 1)
  }
}
