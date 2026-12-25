import CoreText
import Foundation

enum TextLayout {
  private static func lines(_ text: String, width: CGFloat, size: CGFloat, color: CGColor)
    -> [CTLine]
  {
    let font = CTFontCreateUIFontForLanguage(.system, size, nil)!
    let string = NSAttributedString(
      string: text,
      attributes: [
        .init(kCTFontAttributeName as String): font,
        .init(kCTForegroundColorAttributeName as String): color,
      ])
    let typesetter = CTTypesetterCreateWithAttributedString(string)
    var result: [CTLine] = []
    var index = 0
    while index < string.length {
      let count = CTTypesetterSuggestClusterBreak(typesetter, index, width)
      guard count > 0 else { return [] }
      result.append(CTTypesetterCreateLine(typesetter, CFRange(location: index, length: count)))
      index += count
    }
    return result
  }

  static func annotation(
    _ text: String, at anchor: CGPoint, in selection: CGRect,
    scale: CGFloat, ink: Ink, fontSize: CGFloat? = nil
  ) -> Annotation? {
    let available = selection.insetBy(dx: 2, dy: 2)
    let sizes =
      fontSize.map { [$0] } ?? stride(from: 18, through: 12, by: -1).map { CGFloat($0) / scale }
    for size in sizes {
      let rows = lines(text, width: available.width, size: size, color: ink.color)
      let height = CGFloat(rows.count) * size * 1.4
      guard !rows.isEmpty, height <= available.height else { continue }
      let width = rows.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 0
      guard width <= available.width else { continue }
      let boxWidth = min(available.width, ceil(width) + 1)
      let x = min(max(anchor.x, available.minX), available.maxX - boxWidth)
      let y = min(max(anchor.y, available.minY), available.maxY - height)
      return Annotation(
        tool: .text, ink: ink, width: size,
        points: [CGPoint(x: x, y: y), CGPoint(x: x + boxWidth, y: y + height)], text: text)
    }
    return nil
  }

  static func drawNumber(
    _ text: String, in rect: CGRect, size: CGFloat, color: CGColor, on c: CGContext
  ) {
    guard let line = lines(text, width: rect.width, size: size, color: color).first else { return }
    let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    c.textMatrix = .identity
    c.translateBy(x: rect.midX, y: rect.midY)
    c.scaleBy(x: 1, y: -1)
    c.textPosition = CGPoint(x: -box.midX, y: -box.midY)
    CTLineDraw(line, c)
  }

  static func draw(_ text: String, in rect: CGRect, size: CGFloat, color: CGColor, on c: CGContext)
  {
    c.textMatrix = .identity
    c.translateBy(x: rect.minX, y: rect.minY)
    c.scaleBy(x: 1, y: -1)
    for (index, line) in lines(text, width: rect.width, size: size, color: color).enumerated() {
      c.textPosition = CGPoint(x: 0, y: -size * (1.05 + CGFloat(index) * 1.4))
      CTLineDraw(line, c)
    }
  }
}
