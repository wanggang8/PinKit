import CoreGraphics

struct ImageSpace: Equatable {
  let pixels: CGSize
  let viewport: CGRect

  init(pixels: CGSize, bounds: CGRect, scrollOffset: CGFloat? = nil, pixelScale: CGFloat = 1) {
    self.pixels = pixels
    let scale = min(
      bounds.width / pixels.width,
      scrollOffset == nil ? bounds.height / pixels.height : 1 / pixelScale)
    let size = CGSize(width: pixels.width * scale, height: pixels.height * scale)
    let overflow = size.height - bounds.height
    let y =
      overflow > 0
      ? bounds.minY - min(overflow, max(0, scrollOffset ?? 0)) : bounds.midY - size.height / 2
    viewport = CGRect(
      x: bounds.midX - size.width / 2, y: y,
      width: size.width, height: size.height)
  }

  var scale: CGFloat { viewport.width / pixels.width }

  func pixel(_ point: CGPoint) -> CGPoint {
    CGPoint(
      x: min(pixels.width, max(0, (point.x - viewport.minX) / scale)),
      y: min(pixels.height, max(0, (point.y - viewport.minY) / scale)))
  }

  func viewRect(_ rect: CGRect) -> CGRect {
    CGRect(
      x: viewport.minX + rect.minX * scale, y: viewport.minY + rect.minY * scale,
      width: rect.width * scale, height: rect.height * scale)
  }

  static func rectangle(_ a: CGPoint, _ b: CGPoint) -> CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
  }
}

enum Handle: CaseIterable {
  case nw, n, ne, e, se, s, sw, w

  func point(in r: CGRect) -> CGPoint {
    switch self {
    case .nw: CGPoint(x: r.minX, y: r.minY)
    case .n: CGPoint(x: r.midX, y: r.minY)
    case .ne: CGPoint(x: r.maxX, y: r.minY)
    case .e: CGPoint(x: r.maxX, y: r.midY)
    case .se: CGPoint(x: r.maxX, y: r.maxY)
    case .s: CGPoint(x: r.midX, y: r.maxY)
    case .sw: CGPoint(x: r.minX, y: r.maxY)
    case .w: CGPoint(x: r.minX, y: r.midY)
    }
  }

  static func hit(_ p: CGPoint, in r: CGRect) -> Handle? {
    let dx = min(12, r.width / 5)
    let dy = min(12, r.height / 5)
    return allCases.first {
      let h = $0.point(in: r)
      return abs(h.x - p.x) <= dx && abs(h.y - p.y) <= dy
    }
  }

  func resize(_ r: CGRect, by delta: CGPoint, within size: CGSize) -> CGRect {
    var left = r.minX
    var right = r.maxX
    var top = r.minY
    var bottom = r.maxY
    let limit = Selection.minimum
    switch self {
    case .nw, .w, .sw: left = min(right - limit, max(0, left + delta.x))
    case .ne, .e, .se: right = max(left + limit, min(size.width, right + delta.x))
    default: break
    }
    switch self {
    case .nw, .n, .ne: top = min(bottom - limit, max(0, top + delta.y))
    case .sw, .s, .se: bottom = max(top + limit, min(size.height, bottom + delta.y))
    default: break
    }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }
}

struct Selection: Equatable {
  static let minimum: CGFloat = 24
  var rect: CGRect
  private var annotations: [Annotation] = []
  private var translation = CGPoint.zero

  // Moves share the annotation buffer with undo snapshots. Resizing only changes the clip.
  var marks: LazyMapCollection<[Annotation], Annotation> {
    annotations.lazy.map { [translation] mark in
      var placed = mark
      placed.offset.x += translation.x
      placed.offset.y += translation.y
      return placed
    }
  }

  private func localMark(_ mark: Annotation) -> Annotation {
    var local = mark
    local.offset.x -= translation.x
    local.offset.y -= translation.y
    return local
  }

  mutating func add(_ mark: Annotation) {
    annotations.append(localMark(mark))
  }

  mutating func replace(_ index: Int, with mark: Annotation) {
    annotations[index] = localMark(mark)
  }

  mutating func remove(_ index: Int) {
    annotations.remove(at: index)
  }

  func annotation(at point: CGPoint, tolerance: CGFloat) -> Int? {
    guard rect.contains(point) else { return nil }
    let order = marks.indices.reversed()
    return order.first {
      marks[$0].tool == .solid && marks[$0].contains(point, tolerance: tolerance)
    }
      ?? order.first { marks[$0].contains(point, tolerance: tolerance) }
  }

  init?(_ rect: CGRect) {
    guard rect.width >= Self.minimum, rect.height >= Self.minimum else { return nil }
    self.rect = rect.integral
  }

  mutating func move(by delta: CGPoint, within size: CGSize) {
    let x = max(-rect.minX, min(delta.x, size.width - rect.maxX))
    let y = max(-rect.minY, min(delta.y, size.height - rect.maxY))
    rect = rect.offsetBy(dx: x, dy: y)
    if !annotations.isEmpty {
      translation.x += x
      translation.y += y
    }
  }
}

struct Editor {
  private(set) var selection: Selection?
  private var past: [Selection] = []
  private var future: [Selection] = []
  var canUndo: Bool { !past.isEmpty }
  var canRedo: Bool { !future.isEmpty }
  var hasMarks: Bool {
    selection?.marks.isEmpty == false || past.contains { !$0.marks.isEmpty }
      || future.contains { !$0.marks.isEmpty }
  }

  func rebased(to area: CGRect) -> Editor {
    func local(_ value: Selection) -> Selection {
      var copy = value
      copy.move(by: CGPoint(x: -area.minX, y: -area.minY), within: area.size)
      return copy
    }
    var copy = Editor()
    copy.selection = selection.map(local)
    // Stop at the first operation that would require pixels outside the crop.
    copy.past = past.reversed().prefix { area.contains($0.rect) }.reversed().map(local)
    copy.future = future.reversed().prefix { area.contains($0.rect) }.reversed().map(local)
    return copy
  }

  mutating func commit(_ next: Selection) {
    guard next != selection else { return }
    if let selection { past.append(selection) }
    selection = next
    future.removeAll()
  }

  mutating func undo() {
    guard let selection, let previous = past.popLast() else { return }
    future.append(selection)
    self.selection = previous
  }

  mutating func redo() {
    guard let selection, let next = future.popLast() else { return }
    past.append(selection)
    self.selection = next
  }
}
