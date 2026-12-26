import CoreGraphics
import Foundation

// Each accepted frame contributes only the new rows. Cropped CGImages alone would
// keep all the original screen buffers alive.
actor ScrollStitcher {
  enum Status: Equatable {
    case ready, down, up, tooFast, reversed, limit
  }

  struct Progress {
    let width: Int
    let height: Int
    let preview: CGImage
    let status: Status
  }

  static let maximumHeight = 32_768
  private let pixelLimit: Int
  private var previous: Profile?
  private var rejected: CGImage?
  private var lastFrameRows: [UInt64]?
  private var strips = [CGImage]()
  private var edge: CGImage?
  private var height = 0
  private var direction = 0
  private var preview: CGImage?
  private var status: Status?

  init(pixelLimit: Int = Clip.maximumPixels) {
    self.pixelLimit = pixelLimit
  }

  func adjustment() -> ScrollJoin? {
    guard let frame = rejected, let seam = strips.last, status == .tooFast else { return nil }
    return ScrollJoin(frame: frame, seam: seam, fixed: edge?.height ?? 0, direction: direction)
  }

  func accept(_ join: ScrollJoin) throws -> Progress {
    guard rejected === join.frame, status == .tooFast,
      join.range.contains(join.overlap), direction == 0 || (direction < 0) == join.upward,
      let result = try append(join.frame, correction: join, automatic: nil)
    else { throw CaptureError.render }
    return result
  }

  func append(_ frame: CGImage, automatic: ScrollDirection? = nil) throws -> Progress? {
    try append(frame, correction: nil, automatic: automatic)
  }

  private func append(_ frame: CGImage, correction: ScrollJoin?, automatic: ScrollDirection?) throws
    -> Progress?
  {
    try Task.checkCancellation()
    let w = frame.width
    let h = frame.height
    guard h >= 24, w >= 24, h <= Self.maximumHeight, w <= pixelLimit / h else {
      throw ClipboardError.tooLarge
    }
    if let first = strips.first, w != first.width || h != previous?.rows.count {
      throw CaptureError.displayChanged
    }
    guard status != .limit else { return nil }
    func progress(_ state: Status) -> Progress? {
      guard let preview else { return nil }
      status = state
      return Progress(width: w, height: height, preview: preview, status: state)
    }

    let next = try Self.profile(frame)
    if correction == nil, lastFrameRows == next.rows {
      if rejected != nil { rejected = frame }
      return nil
    }
    lastFrameRows = next.rows
    rejected = nil
    func reject() -> Progress? {
      rejected = frame
      return status == .tooFast ? nil : progress(.tooFast)
    }
    var count = h
    if let previous {
      let move: (delta: Int, edge: Int)
      if let correction {
        move = (correction.delta, correction.fixed)
      } else if let match = try Self.offset(previous, next) {
        move = match
      } else {
        return reject()
      }
      if move.delta == 0 {
        if status == .tooFast || status == .reversed {
          return progress(direction == 0 ? .ready : direction > 0 ? .down : .up)
        }
        return nil
      }
      let shift = move.delta
      let expected = direction == 0 ? (automatic?.rawValue ?? 0) : direction
      if expected != 0 && expected != shift.signum() {
        // Ignore a late sub-point correction without moving the accepted seam.
        if automatic != nil, abs(shift) <= 2 { return nil }
        return status == .reversed ? nil : progress(.reversed)
      }
      count = abs(shift)
      if direction != 0, correction == nil {
        let inset = edge?.height ?? 0
        let fixed = shift < 0 ? 0..<inset : (h - inset)..<h
        guard move.edge <= inset, inset + count <= h,
          fixed.allSatisfy({ previous.matches($0, in: next, at: $0) })
        else {
          return reject()
        }
      } else if direction == 0, move.edge > 0, let first = strips.first {
        let top = shift < 0
        guard
          let cap = first.cropping(
            to: CGRect(x: 0, y: top ? 0 : h - move.edge, width: w, height: move.edge)),
          let body = first.cropping(
            to: CGRect(x: 0, y: top ? move.edge : 0, width: w, height: h - move.edge))
        else { throw CaptureError.render }
        edge = cap
        strips[0] = body
      }
      direction = shift.signum()
    }

    let maxHeight = min(Self.maximumHeight, pixelLimit / w)
    guard count <= maxHeight - height else { return progress(.limit) }
    let inset = edge?.height ?? 0
    let area = CGRect(x: 0, y: direction < 0 ? inset : h - count - inset, width: w, height: count)
    guard let crop = frame.cropping(to: area),
      let strip = Renderer.bitmap(width: w, height: count)
    else { throw CaptureError.render }
    strip.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: count))
    guard let pixels = strip.makeImage() else { throw CaptureError.render }

    // Only the thumbnail is redrawn during capture. The export is assembled once.
    let scale = min(1, 128 / CGFloat(w), 2048 / CGFloat(height + count))
    let width = max(1, Int((CGFloat(w) * scale).rounded()))
    let length = max(1, Int((CGFloat(height + count) * scale).rounded()))
    guard let small = Renderer.bitmap(width: width, height: length) else {
      throw CaptureError.render
    }
    let added = CGFloat(length) * CGFloat(count) / CGFloat(height + count)
    let old = CGFloat(length) - added
    if let preview {
      small.draw(
        preview, in: CGRect(x: 0, y: direction < 0 ? 0 : added, width: CGFloat(width), height: old))
    }
    let cap = CGFloat(length) * CGFloat(inset) / CGFloat(height + count)
    small.draw(
      pixels,
      in: CGRect(x: 0, y: direction < 0 ? old - cap : cap, width: CGFloat(width), height: added))
    if let edge {
      small.draw(
        edge,
        in: CGRect(
          x: 0, y: direction < 0 ? CGFloat(length) - cap : 0, width: CGFloat(width), height: cap))
    }
    guard let thumbnail = small.makeImage() else { throw CaptureError.render }
    preview = thumbnail
    strips.append(pixels)
    previous = next
    height += count
    if height == maxHeight { return progress(.limit) }
    return progress(direction == 0 ? .ready : direction > 0 ? .down : .up)
  }

  func finish() throws -> CGImage {
    try Task.checkCancellation()
    guard let width = strips.first?.width,
      let canvas = Renderer.bitmap(width: width, height: height)
    else { throw CaptureError.render }
    if let edge { strips.append(edge) }
    var y = direction < 0 ? height : 0
    while let piece = strips.popLast() {
      try Task.checkCancellation()
      if direction < 0 { y -= piece.height }
      canvas.draw(piece, in: CGRect(x: 0, y: y, width: width, height: piece.height))
      if direction >= 0 { y += piece.height }
    }
    guard let result = canvas.makeImage() else { throw CaptureError.render }
    return result
  }

  private struct Profile {
    let rows: [UInt64]
    let sample: CGContext

    let columns: Range<Int>

    init(sample: CGContext, columns: Range<Int>) throws {
      guard let bytes = sample.data else { throw CaptureError.render }
      self.columns = columns
      self.sample = sample
      rows = (0..<sample.height).map { y in
        let line = bytes.advanced(by: y * sample.bytesPerRow).assumingMemoryBound(to: UInt32.self)
        var value: UInt64 = 0
        for x in columns { value = value &* 16_777_619 ^ UInt64(line[x]) }
        return value
      }
    }

    func rowEdgeHashes() -> [UInt64] {
      guard let bytes = sample.data else { return [] }
      let xs = columns
      return rows.indices.map { y in
        let p = bytes.advanced(by: y * sample.bytesPerRow).assumingMemoryBound(to: UInt8.self)
        func brightness(_ x: Int) -> Int {
          let i = x * 4
          return Int(p[i]) + Int(p[i + 1]) + Int(p[i + 2])
        }
        var previous = brightness(xs.lowerBound)
        var key: UInt64 = 0
        for x in xs.dropFirst() {
          let value = brightness(x)
          if abs(value - previous) >= 96 {
            key = key &* 16_777_619 ^ UInt64(x * 2 + (value > previous ? 1 : 0))
          }
          previous = value
        }
        return key
      }
    }

    func matches(_ y: Int, in other: Profile, at otherY: Int) -> Bool {
      changedPixels(y, in: other, at: otherY, budget: 0) != nil
    }

    func changedPixels(_ y: Int, in other: Profile, at otherY: Int, budget: Int, peak: Int = 255)
      -> Int?
    {
      if rows[y] == other.rows[otherY] { return 0 }
      guard let a = sample.data, let b = other.sample.data else { return nil }
      let first = a.advanced(by: y * sample.bytesPerRow).assumingMemoryBound(to: UInt8.self)
      let second = b.advanced(by: otherY * other.sample.bytesPerRow).assumingMemoryBound(
        to: UInt8.self)
      var count = 0
      for x in columns {
        let start = x * 4
        var difference = 0
        for i in start..<(start + 4) {
          difference = max(difference, abs(Int(first[i]) - Int(second[i])))
        }
        if difference > 3 {
          count += 1
          if count > budget || difference > peak { return nil }
        }
      }
      return count
    }

    func localRepaintRows(in other: Profile) -> Int? {
      var remaining = rows.count * columns.count / 100
      var affected = 0
      for y in rows.indices where rows[y] != other.rows[y] {
        guard let count = changedPixels(y, in: other, at: y, budget: remaining) else {
          return nil
        }
        remaining -= count
        if count > 0 { affected += 1 }
        if affected * 4 > rows.count { return nil }
      }
      return affected
    }
  }

  // Keep the vertical resolution. Ignore the margins where scroll indicators move.
  private static func profile(_ image: CGImage) throws -> Profile {
    let width = min(160, image.width)
    guard let sample = Renderer.bitmap(width: width, height: image.height) else {
      throw CaptureError.render
    }
    sample.interpolationQuality = .none
    sample.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
    let inset = max(1, width / 24)
    return try Profile(sample: sample, columns: inset..<(width - inset))
  }

  private static func offset(_ a: Profile, _ b: Profile) throws -> (delta: Int, edge: Int)? {
    if let full = match(a, b) { return full }
    let margin = a.columns.count / 6
    var result: (delta: Int, edge: Int)?
    for band in [a.columns.dropFirst(margin), a.columns.dropLast(margin)] {
      let left = try Profile(sample: a.sample, columns: band)
      let right = try Profile(sample: b.sample, columns: band)
      guard let motion = match(left, right) else { continue }
      if let prior = result {
        guard prior.delta == motion.delta else { return nil }
        result = (motion.delta, min(prior.edge, motion.edge))
      } else {
        result = motion
      }
    }
    // A badge can repaint after the scroll has settled. Never let it outrank a measured shift.
    if result == nil, a.localRepaintRows(in: b) != nil { return (0, 0) }
    return result
  }

  // Unique rows vote for an offset. Repeated blank or patterned rows cannot
  // establish a match. Validate the entire overlap before accepting a seam.
  private static func match(_ a: Profile, _ b: Profile) -> (delta: Int, edge: Int)? {
    if a.rows == b.rows { return (0, 0) }
    if let delta = displacement(a.rows, b.rows),
      let edge = verifiedEdge(a, b, delta: delta)
    {
      return (delta, edge)
    }
    if a.rows.indices.allSatisfy({ a.matches($0, in: b, at: $0) }) { return (0, 0) }
    guard let delta = displacement(a.rowEdgeHashes(), b.rowEdgeHashes()),
      let edge = verifiedEdge(a, b, delta: delta)
    else { return nil }
    return (delta, edge)
  }

  private static func displacement(_ old: [UInt64], _ new: [UInt64]) -> Int? {
    var index: [UInt64: Int] = [:]
    for (y, line) in old.enumerated() {
      index[line] = index[line] == nil ? y : -1
    }
    var votes: [Int: Int] = [:]
    for (y, line) in new.enumerated() {
      // A row that is still at its source can reappear in a badge without scrolling.
      guard let from = index[line], from >= 0, new[from] != line else { continue }
      votes[from - y, default: 0] += 1
    }
    guard let (delta, support) = votes.max(by: { $0.value < $1.value }),
      support >= 3, !votes.contains(where: { $0.key != delta && $0.value >= support }),
      abs(delta) <= old.count * 4 / 5
    else { return nil }
    return delta
  }

  private static func verifiedEdge(_ a: Profile, _ b: Profile, delta: Int) -> Int? {
    let overlap = a.rows.count - abs(delta)
    func aligned(_ y: Int) -> Bool {
      a.matches(y + max(delta, 0), in: b, at: y + max(-delta, 0))
    }
    guard let body = movingRange(a, b, overlap: overlap, matches: aligned),
      body.count >= 3, abs(delta) <= body.count * 4
    else { return nil }
    // A small animation can look like a moving strip between two large fixed bars.
    // Its offset must improve alignment across the whole overlap.
    if body.count < overlap, let stationary = a.localRepaintRows(in: b) {
      var mismatches = 0
      for y in 0..<overlap where !aligned(y) {
        mismatches += 1
        if mismatches >= stationary { return nil }
      }
    }
    var score = 0
    for y in body {
      if a.changedPixels(
        y + max(delta, 0), in: b, at: y + max(-delta, 0),
        budget: a.columns.count / 8, peak: 16) != nil
      {
        score += 1
      }
    }
    guard score * 10 >= body.count * 9 else { return nil }
    return delta > 0 ? overlap - body.upperBound : body.lowerBound
  }

  private static func movingRange(
    _ old: Profile, _ new: Profile, overlap: Int,
    matches: (Int) -> Bool
  ) -> Range<Int>? {
    var top = 0
    var bottom = 0
    while top < overlap, old.matches(top, in: new, at: top) { top += 1 }
    while top > 0, matches(top - 1) { top -= 1 }
    let last = old.rows.count - 1
    while bottom < overlap, old.matches(last - bottom, in: new, at: last - bottom) {
      bottom += 1
    }
    while bottom > 0, matches(overlap - bottom) { bottom -= 1 }
    guard top + bottom < overlap else { return nil }
    return top..<(overlap - bottom)
  }
}
