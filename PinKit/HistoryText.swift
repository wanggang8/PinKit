import Foundation

enum HistoryText {
  static let blockSize = 128 * 1024
  static let indexLimit = 65_536

  static func prefix(_ text: String, limit: Int) -> String {
    let scalars = text.unicodeScalars
    guard var stop = scalars.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex),
      stop < text.endIndex
    else { return text }
    while String.Index(stop, within: text) == nil { scalars.formIndex(before: &stop) }
    return String(text[..<stop])
  }

  static func boundary(_ offset: Int, in text: String) -> String.Index {
    let units = text.utf16
    var i =
      units.index(units.startIndex, offsetBy: max(0, offset), limitedBy: units.endIndex)
      ?? units.endIndex
    while i < text.endIndex && String.Index(i, within: text) == nil { units.formIndex(after: &i) }
    return i
  }

  // Drop the unfinished character at a read boundary. A single oversized cluster needs more bytes.
  static func decode(_ data: Data, final: Bool) throws -> String? {
    var end = data.endIndex
    if !final {
      end -= 1
      while end > data.startIndex && (data[end] & 0xc0) == 0x80 { end -= 1 }
    }
    guard let value = String(data: data[..<end], encoding: .utf8) else {
      throw HistoryError.invalidText
    }
    if final { return value }
    guard !value.isEmpty else { return nil }
    let last = value.index(before: value.endIndex)
    return last == value.startIndex ? nil : String(value[..<last])
  }
}

extension HistoryStore {
  nonisolated func preview(_ row: HistoryRow, offset: Int?, matches: [NSRange], pageIndex: Int = 0)
    async throws -> HistoryPage
  {
    let anchor = matches.first?.location ?? 0
    let origin = offset ?? (anchor < HistoryPage.length ? 0 : anchor - 512)
    let nominal = origin + pageIndex * HistoryPage.length
    let start = min(max(0, nominal), max(0, row.textLength - 1))
    let end = min(row.textLength, max(start + 1, nominal + HistoryPage.length))
    if !row.truncated { return HistoryPage(row.preview, offset: start, end: end, matches: matches) }
    if row.kind != .text || row.textLength <= HistoryText.indexLimit {
      return try await HistoryPage(indexedContent(row), offset: start, end: end, matches: matches)
    }
    return try await textPage(row, start: start, end: end, matches: matches)
  }
}

// Keep exact matches ahead of fuzzy ones, including when a later block contains the first literal.
struct HistoryTextScanner: Sendable {
  let query: String
  private let asciiNeedle: String?
  private var overlap = ""
  private var consumed = 0
  private var next: String.Index
  private var ranges = [NSRange]()
  private var excerpt = ""

  init(_ query: String) {
    self.query = query
    next = query.startIndex
    asciiNeedle =
      query.utf8.count == query.utf16.count && !query.utf8.contains(13) ? query.lowercased() : nil
  }

  var fuzzyMatch: HistoryMatch? {
    guard next == query.endIndex, !ranges.isEmpty else { return nil }
    return HistoryMatch(rank: .subsequence, ranges: ranges, excerpt: excerpt)
  }

  mutating func scan(_ block: String) -> HistoryMatch? {
    guard !query.isEmpty else { return nil }
    if !ranges.isEmpty && excerpt.utf16.count < 100 {
      excerpt = HistoryMatch.snippet((excerpt + block) as NSString, from: 0)
    }
    let base = consumed - overlap.utf16.count
    let window = overlap + block
    let length = window.utf16.count
    let skip = consumed - base
    let ascii = asciiNeedle != nil && length == window.utf8.count
    let source = window as NSString
    let hit: NSRange?
    if ascii, let needle = asciiNeedle {
      hit = window.lowercased().withCString { start -> NSRange? in
        if let ptr = needle.withCString({ memmem(start, length, $0, needle.utf8.count) }) {
          return NSRange(
            location: UnsafeRawPointer(start).distance(to: UnsafeRawPointer(ptr)),
            length: needle.utf8.count)
        }
        var offset = skip
        while next < query.endIndex && offset < length && !Task.isCancelled {
          guard let ptr = memchr(start + offset, Int32(nextByte(in: needle)), length - offset)
          else {
            break
          }
          let found = UnsafeRawPointer(start).distance(to: UnsafeRawPointer(ptr))
          append(NSRange(location: found, length: 1), base: base, source: source)
          offset = found + 1
        }
        return nil
      }
    } else {
      // Folding can change UTF-16 offsets. Use it only to rule out absent ASCII tokens.
      var literalPossible = true
      var fuzzyPossible = next < query.endIndex
      if let needle = asciiNeedle {
        let folded = window.folding(options: .caseInsensitive, locale: nil)
        folded.withCString { bytes in
          literalPossible = needle.withCString {
            memmem(bytes, folded.utf8.count, $0, needle.utf8.count) != nil
          }
          if fuzzyPossible {
            fuzzyPossible = memchr(bytes, Int32(nextByte(in: needle)), folded.utf8.count) != nil
          }
        }
      }
      if literalPossible {
        let range = source.range(of: query, options: .caseInsensitive)
        hit = range.location == NSNotFound ? nil : range
      } else {
        hit = nil
      }
      if hit == nil && fuzzyPossible {
        var offset = skip
        while next < query.endIndex && offset < length && !Task.isCancelled {
          let part = source.range(
            of: String(query[next]), options: .caseInsensitive,
            range: NSRange(location: offset, length: length - offset))
          guard part.location != NSNotFound else { break }
          append(part, base: base, source: source)
          offset = NSMaxRange(part)
        }
      }
    }
    if let hit {
      return HistoryMatch(
        rank: .literal, ranges: [NSRange(location: base + hit.location, length: hit.length)],
        excerpt: HistoryMatch.snippet(source, from: hit.location))
    }
    // Allow for canonical decompositions and case folding in Foundation matches.
    let keep = min(length, query.utf16.count * 4)
    overlap = source.substring(
      with: source.rangeOfComposedCharacterSequences(
        for: NSRange(location: length - keep, length: keep)))
    consumed = base + length
    return nil
  }

  private func nextByte(in needle: String) -> UInt8 {
    let offset = query.utf8.distance(from: query.startIndex, to: next)
    return needle.utf8[needle.utf8.index(needle.startIndex, offsetBy: offset)]
  }

  private mutating func append(_ part: NSRange, base: Int, source: NSString) {
    if ranges.isEmpty { excerpt = HistoryMatch.snippet(source, from: part.location) }
    let start = base + part.location
    if let last = ranges.last, NSMaxRange(last) == start {
      ranges[ranges.count - 1].length += part.length
    } else {
      ranges.append(NSRange(location: start, length: part.length))
    }
    query.formIndex(after: &next)
  }
}

struct HistoryTextInfo {
  let prefix: String
  let summary: String
  let length: Int
  let offsets: [(units: Int, bytes: Int)]

  init(_ text: String, limited: Bool = false) {
    prefix = HistoryText.prefix(text, limit: HistoryText.indexLimit)
    summary = HistoryText.prefix(prefix, limit: 512)
    length = limited ? prefix.utf16.count : text.utf16.count
    offsets = []
  }

  init(byteCount: Int, read: (Int) throws -> String) throws {
    var head = ""
    var points = [(units: Int, bytes: Int)]()
    var bytes = 0
    var units = 0
    while bytes < byteCount {
      try Task.checkCancellation()
      let block = try read(bytes)
      if head.utf8.count < HistoryText.indexLimit * 4 { head += block }
      bytes += block.utf8.count
      units += block.utf16.count
      if bytes < byteCount { points.append((units, bytes)) }
    }
    prefix = HistoryText.prefix(head, limit: HistoryText.indexLimit)
    summary = HistoryText.prefix(prefix, limit: 512)
    length = units
    offsets = bytes == units ? [] : points
  }

  static func prepare(_ clip: Clip) throws -> Self {
    guard clip.kind == .text else {
      return HistoryTextInfo(clip.searchableText, limited: clip.kind.isImage)
    }
    let data = clip.data
    return try HistoryTextInfo(byteCount: data.count) { offset in
      var size = min(data.count - offset, HistoryText.blockSize + 1)
      while true {
        try Task.checkCancellation()
        let start = data.startIndex + offset
        let end = start + size
        if let part = try HistoryText.decode(data[start..<end], final: end == data.endIndex) {
          return part
        }
        size = min(data.count - offset, size * 2)
      }
    }
  }
}

// The trigram tokenizer cannot find one- or two-scalar queries. Store unique Han terms per row.
struct HanQuery {
  let term: String
  let characters: String

  init?(_ query: String) {
    guard !query.isEmpty, query.unicodeScalars.prefix(3).count < 3 else { return nil }
    let normalized = query.precomposedStringWithCanonicalMapping
    guard !normalized.isEmpty, normalized.unicodeScalars.allSatisfy(Self.isHan) else { return nil }
    term = normalized
    characters = normalized.unicodeScalars.map(String.init).joined(separator: " AND ")
  }

  static func isHan(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x3400...0x4dbf, 0x4e00...0x9fff, 0x20000...0x323af: true
    default: false
    }
  }

  static func tokens(_ text: String) throws -> String {
    guard text.utf8.count != text.utf16.count else { return "" }
    var terms = Set<UInt64>()
    var previous: Unicode.Scalar?
    var out = ""
    for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
      guard isHan(scalar) else {
        previous = nil
        continue
      }
      let code = UInt64(scalar.value)
      if terms.insert(code).inserted {
        out.unicodeScalars.append(scalar)
        out += " "
      }
      if let prior = previous, terms.insert(UInt64(prior.value) << 32 | code).inserted {
        out.unicodeScalars.append(prior)
        out.unicodeScalars.append(scalar)
        out += " "
      }
      previous = scalar
    }
    try Task.checkCancellation()
    return out
  }
}
