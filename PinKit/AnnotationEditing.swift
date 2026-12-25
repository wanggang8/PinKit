import CoreGraphics

extension Annotation {
  var bounds: CGRect {
    guard let first = points.first, let last = points.last else { return .null }
    var r = ImageSpace.rectangle(first, last)
    if tool == .pencil || tool == .highlight {
      for point in points.dropFirst() { r = r.union(CGRect(origin: point, size: .zero)) }
    }
    return r.offsetBy(dx: offset.x, dy: offset.y)
  }

  enum Grip {
    case endpoint(Int)
    case corner(Handle)
  }

  var grips: [(Grip, CGPoint)] {
    switch tool {
    case .arrow:
      return points.enumerated().map { i, p in
        (.endpoint(i), CGPoint(x: p.x + offset.x, y: p.y + offset.y))
      }
    case .rectangle, .ellipse, .mosaic, .solid:
      let r = bounds
      return [Handle.nw, .ne, .sw, .se].map { (.corner($0), $0.point(in: r)) }
    default: return []
    }
  }

  func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
    let r = bounds
    let radius = tolerance + width / 2
    guard r.insetBy(dx: -radius, dy: -radius).contains(point) else { return false }
    let path = CGMutablePath()
    switch tool {
    case .move: return false
    case .rectangle: path.addRect(r)
    case .ellipse: path.addEllipse(in: r)
    case .arrow, .pencil, .highlight:
      path.addLines(
        between: points, transform: CGAffineTransform(translationX: offset.x, y: offset.y))
    case .mosaic, .solid, .number, .text:
      return r.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
    }
    return path.copy(
      strokingWithWidth: 2 * radius, lineCap: .round, lineJoin: .round, miterLimit: 1
    ).contains(point)
  }

  mutating func drag(_ grip: Grip?, by delta: CGPoint, in region: CGRect) {
    guard delta != .zero else { return }
    func shifted(_ p: CGPoint) -> CGPoint {
      CGPoint(
        x: min(region.maxX, max(region.minX, p.x + delta.x)),
        y: min(region.maxY, max(region.minY, p.y + delta.y)))
    }
    let r = bounds
    switch grip {
    case .endpoint(let i):
      let p = shifted(CGPoint(x: points[i].x + offset.x, y: points[i].y + offset.y))
      let next = CGPoint(x: p.x - offset.x, y: p.y - offset.y)
      if next != points[1 - i] { points[i] = next }
    case .corner(let corner):
      let opposite = CGPoint(
        x: corner == .nw || corner == .sw ? r.maxX : r.minX,
        y: corner == .nw || corner == .ne ? r.maxY : r.minY)
      let next = ImageSpace.rectangle(opposite, shifted(corner.point(in: r)))
      guard next.width >= 1, next.height >= 1 else { return }
      points = [next.origin, CGPoint(x: next.maxX, y: next.maxY)]
      offset = .zero
    case nil:
      offset.x += max(min(0, region.minX - r.minX), min(delta.x, max(0, region.maxX - r.maxX)))
      offset.y += max(min(0, region.minY - r.minY), min(delta.y, max(0, region.maxY - r.maxY)))
    }
  }
}
