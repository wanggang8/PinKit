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
  private var strips = [CGImage]()
  private var edge: CGImage?
  private var height = 0
  private var direction = 0
  private var preview: CGImage?
  private var status: Status?

  init(pixelLimit: Int = Clip.maximumPixels) {
    self.pixelLimit = pixelLimit
  }

  func append(_ frame: CGImage) throws -> Progress? {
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
    var count = h
    if let previous {
      if previous.rows == next.rows {
        if status == .tooFast || status == .reversed {
          return progress(direction == 0 ? .ready : direction > 0 ? .down : .up)
        }
        return nil
      }
      guard let move = Self.offset(previous, next) else {
        return status == .tooFast ? nil : progress(.tooFast)
      }
      let shift = move.delta
      if direction != 0 && direction != shift.signum() {
        return status == .reversed ? nil : progress(.reversed)
      }
      count = abs(shift)
      if direction != 0 {
        let inset = edge?.height ?? 0
        let unchanged =
          shift < 0
          ? previous.rows.prefix(inset) == next.rows.prefix(inset)
          : previous.rows.suffix(inset) == next.rows.suffix(inset)
        guard move.edge <= inset, unchanged, inset + count <= h else {
          return status == .tooFast ? nil : progress(.tooFast)
        }
      } else if move.edge > 0, let first = strips.first {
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

    // AppKit can redraw antialiased glyphs a couple of channel levels apart.
    // Only verify an offset already established by unique, exact row matches.
    func resembles(_ y: Int, in other: Profile, at otherY: Int) -> Bool {
      guard let a = sample.data, let b = other.sample.data else { return false }
      let first = a.advanced(by: y * sample.bytesPerRow).assumingMemoryBound(to: UInt8.self)
      let second = b.advanced(by: otherY * other.sample.bytesPerRow).assumingMemoryBound(to: UInt8.self)
      let inset = max(1, sample.width / 24)
      var changed = 0
      for x in inset..<(sample.width - inset) {
        let i = x * 4
        var different = false
        for c in i..<(i + 4) where first[c] != second[c] {
          if abs(Int(first[c]) - Int(second[c])) > 2 { return false }
          different = true
        }
        if different {
          changed += 1
          if changed > sample.width / 16 { return false }
        }
      }
      return true
    }
  }

  // Keep the vertical resolution. Ignore the margins where scroll indicators move.
  private static func profile(_ image: CGImage) throws -> Profile {
    let width = min(160, image.width)
    guard let sample = Renderer.bitmap(width: width, height: image.height),
      let bytes = sample.data
    else { throw CaptureError.render }
    sample.interpolationQuality = .none
    sample.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
    let inset = max(1, width / 24)
    let rows = (0..<image.height).map { y in
      let line = bytes.advanced(by: y * sample.bytesPerRow).assumingMemoryBound(to: UInt32.self)
      var value: UInt64 = 0
      for x in inset..<(width - inset) {
        value = value &* 16_777_619 ^ UInt64(line[x])
      }
      return value
    }
    return Profile(rows: rows, sample: sample)
  }

  // Unique rows vote for an offset. Repeated blank or patterned rows cannot
  // establish a match. Validate the entire overlap before accepting a seam.
  private static func offset(_ a: Profile, _ b: Profile) -> (delta: Int, edge: Int)? {
    let old = a.rows
    let new = b.rows
    var index: [UInt64: Int] = [:]
    for (y, line) in old.enumerated() {
      index[line] = index[line] == nil ? y : -1
    }
    var votes: [Int: Int] = [:]
    for (y, line) in new.enumerated() {
      guard let from = index[line], from >= 0, from != y else { continue }
      votes[from - y, default: 0] += 1
    }
    guard let (delta, support) = votes.max(by: { $0.value < $1.value }),
      support >= 3, !votes.contains(where: { $0.key != delta && $0.value >= support }),
      abs(delta) <= old.count * 4 / 5
    else { return nil }
    let overlap = old.count - abs(delta)
    func matches(_ y: Int) -> Bool { old[y + max(delta, 0)] == new[y + max(-delta, 0)] }
    guard let body = movingRange(old, new, overlap: overlap, matches: matches) else { return nil }
    guard body.count >= 3, abs(delta) <= body.count * 4 else { return nil }
    var score = 0
    for y in body {
      if matches(y) || a.resembles(y + max(delta, 0), in: b, at: y + max(-delta, 0)) {
        score += 1
      }
    }
    guard score * 10 >= body.count * 9 else { return nil }
    return (delta, delta > 0 ? overlap - body.upperBound : body.lowerBound)
  }

  private static func movingRange(
    _ old: [UInt64], _ new: [UInt64], overlap: Int,
    matches: (Int) -> Bool
  ) -> Range<Int>? {
    var top = 0
    var bottom = 0
    while top < overlap, old[top] == new[top] { top += 1 }
    while top > 0, matches(top - 1) { top -= 1 }
    while bottom < overlap, old[old.count - 1 - bottom] == new[new.count - 1 - bottom] {
      bottom += 1
    }
    while bottom > 0, matches(overlap - bottom) { bottom -= 1 }
    guard top + bottom < overlap else { return nil }
    return top..<(overlap - bottom)
  }
}
