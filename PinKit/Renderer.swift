import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum Tool: String, CaseIterable {
  case move = "移动选区"
  case rectangle = "矩形"
  case ellipse = "椭圆"
  case arrow = "箭头"
  case pencil = "画笔"
  case text = "文字"
  case mosaic = "马赛克"

  var symbol: String {
    switch self {
    case .move: "cursorarrow"
    case .rectangle: "rectangle"
    case .ellipse: "oval"
    case .arrow: "arrow.up.right"
    case .pencil: "pencil"
    case .text: "t.square"
    case .mosaic: "checkerboard.rectangle"
    }
  }
}

enum Ink: Int, CaseIterable {
  case red = 0xFF503D
  case yellow = 0xFFCC38
  case green = 0x28DB8B
  case blue = 0x2279FF
  case white = 0xFFFFFF
  case black = 0x192032

  var color: CGColor {
    CGColor(
      srgbRed: CGFloat(rawValue >> 16) / 255, green: CGFloat((rawValue >> 8) & 255) / 255,
      blue: CGFloat(rawValue & 255) / 255, alpha: 1)
  }
}

struct Annotation: Equatable {
  let tool: Tool
  let ink: Ink
  let width: CGFloat
  var points: [CGPoint]
  var text = ""
  var offset = CGPoint.zero

  func draw(in c: CGContext, image: CGImage) {
    guard let a = points.first, let b = points.last else { return }
    c.saveGState()
    defer { c.restoreGState() }
    c.translateBy(x: offset.x, y: offset.y)
    let r = ImageSpace.rectangle(a, b)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    c.setLineWidth(width)
    c.setStrokeColor(ink.color)
    c.setFillColor(ink.color)
    switch tool {
    case .move: break
    case .rectangle: c.stroke(r)
    case .ellipse: c.strokeEllipse(in: r)
    case .pencil:
      c.addLines(between: points)
      c.strokePath()
    case .arrow:
      let length = hypot(b.x - a.x, b.y - a.y)
      let head = min(length * 0.45, width * 5)
      c.translateBy(x: a.x, y: a.y)
      c.rotate(by: atan2(b.y - a.y, b.x - a.x))
      c.move(to: .zero)
      c.addLine(to: CGPoint(x: length - head * 0.7, y: 0))
      c.strokePath()
      c.addLines(between: [
        CGPoint(x: length - head, y: -head * 0.45), CGPoint(x: length, y: 0),
        CGPoint(x: length - head, y: head * 0.45),
      ])
      c.fillPath()
    case .text:
      TextLayout.draw(text, in: r, size: width, color: ink.color, on: c)
    case .mosaic:
      let zone = r.offsetBy(dx: offset.x, dy: offset.y).integral
        .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
      guard !zone.isEmpty else { return }
      let target = zone.offsetBy(dx: -offset.x, dy: -offset.y)
      guard let crop = image.cropping(to: zone),
        let small = Renderer.bitmap(
          width: max(1, Int(zone.width / (width * 4))),
          height: max(1, Int(zone.height / (width * 4))))
      else {
        c.fill(target)
        return
      }
      small.interpolationQuality = .high
      small.draw(crop, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
      guard let pixels = small.makeImage() else {
        c.fill(target)
        return
      }
      c.interpolationQuality = .none
      Renderer.drawImage(pixels, in: target, on: c)
    }
  }
}

enum Renderer {
  static func bitmap(width: Int, height: Int) -> CGContext? {
    guard let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    return CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  }

  // Editor coordinates start at the top left. Quartz image rows need one vertical flip.
  static func drawImage(_ image: CGImage, in rect: CGRect, on c: CGContext) {
    c.saveGState()
    c.translateBy(x: rect.minX, y: rect.maxY)
    c.scaleBy(x: 1, y: -1)
    c.draw(image, in: CGRect(origin: .zero, size: rect.size))
    c.restoreGState()
  }

  static func draw(
    _ image: CGImage, selection: Selection?, draft: Annotation? = nil, on c: CGContext
  ) {
    drawImage(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), on: c)
    guard let selection else { return }
    c.saveGState()
    c.clip(to: selection.rect)
    for mark in selection.marks { mark.draw(in: c, image: image) }
    draft?.draw(in: c, image: image)
    c.restoreGState()
  }

  // OCR reads unannotated pixels, except that user-drawn mosaics are always opaque.
  static func recognitionInput(_ image: CGImage, selection: Selection) async throws -> (
    CGImage, CGRect
  ) {
    try Task.checkCancellation()
    let r = selection.rect
    let masks: [CGRect] = selection.marks.compactMap { mark -> CGRect? in
      guard mark.tool == .mosaic, let start = mark.points.first, let end = mark.points.last else {
        return nil
      }
      let zone = ImageSpace.rectangle(start, end).offsetBy(dx: mark.offset.x, dy: mark.offset.y)
        .integral.intersection(r)
      return zone.isEmpty ? nil : zone
    }
    guard !masks.isEmpty else { return (image, r) }
    guard let c = bitmap(width: Int(r.width), height: Int(r.height)) else {
      throw CaptureError.render
    }
    c.translateBy(x: -r.minX, y: r.maxY)
    c.scaleBy(x: 1, y: -1)
    draw(image, selection: nil, on: c)
    c.setFillColor(CGColor(gray: 0, alpha: 1))
    c.fill(masks)
    guard let masked = c.makeImage() else { throw CaptureError.render }
    return (masked, CGRect(origin: .zero, size: r.size))
  }

  static func png(_ image: CGImage, selection: Selection) throws -> Data {
    let r = selection.rect
    guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(r) else {
      throw CaptureError.render
    }
    if selection.marks.isEmpty, image.colorSpace?.name == CGColorSpace.sRGB,
      let crop = image.cropping(to: r)
    {
      return try encodePNG(crop)
    }
    guard let c = bitmap(width: Int(r.width), height: Int(r.height)) else {
      throw CaptureError.render
    }
    c.translateBy(x: -r.minX, y: r.maxY)
    c.scaleBy(x: 1, y: -1)
    draw(image, selection: selection, on: c)
    guard let output = c.makeImage() else { throw CaptureError.render }
    return try encodePNG(output)
  }

  static func encodePNG(_ output: CGImage) throws -> Data {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, UTType.png.identifier as CFString, 1, nil)
    else { throw CaptureError.render }
    let options = [
      kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_UP]
    ]
    CGImageDestinationAddImage(destination, output, options as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CaptureError.render }
    return data as Data
  }
}
