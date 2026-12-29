import AppKit
import SwiftUI

struct HistoryMatch: Sendable {
  enum Rank: Int, CaseIterable { case literal, subsequence, metadata }
  let rank: Rank
  let ranges: [NSRange]
  let excerpt: String

  static func literal(_ query: String, in text: String) -> Self? {
    let source = text as NSString
    let range = source.range(of: query, options: .caseInsensitive)
    guard range.location != NSNotFound else { return nil }
    return Self(rank: .literal, ranges: [range], excerpt: snippet(source, from: range.location))
  }

  static func find(_ query: String, row: HistoryRow, text: String? = nil) -> Self? {
    let value = text ?? row.preview
    if value.utf8.count > 65_536, value.utf8.count == value.utf16.count,
      query.utf8.count == query.utf16.count, !query.isEmpty
    {
      return asciiMatch(query, in: value) ?? metadata(query, row: row)
    }
    if let hit = literal(query, in: value) { return hit }
    let source = value as NSString
    if !value.isEmpty, let parts = subsequence(query, in: source) {
      return Self(
        rank: .subsequence, ranges: parts, excerpt: snippet(source, from: parts[0].location))
    }
    return metadata(query, row: row)
  }

  // For ASCII, byte offsets are also NSTextView's UTF-16 offsets.
  private static func asciiMatch(_ query: String, in text: String) -> Self? {
    let lower = text.lowercased()
    let needle = query.lowercased()
    let size = lower.utf8.count
    return lower.withCString { start in
      if let address = needle.withCString({ memmem(start, size, $0, needle.utf8.count) }) {
        let offset = UnsafeRawPointer(start).distance(to: UnsafeRawPointer(address))
        return Self(
          rank: .literal, ranges: [NSRange(location: offset, length: needle.utf8.count)],
          excerpt: snippet(text as NSString, from: offset))
      }
      var offset = 0
      var matches = [NSRange]()
      for byte in needle.utf8 {
        guard !Task.isCancelled, let address = memchr(start + offset, Int32(byte), size - offset)
        else { return nil }
        let found = UnsafeRawPointer(start).distance(to: UnsafeRawPointer(address))
        if !matches.isEmpty && found == offset {
          matches[matches.count - 1].length += 1
        } else {
          matches.append(NSRange(location: found, length: 1))
        }
        offset = found + 1
      }
      return Self(
        rank: .subsequence, ranges: matches,
        excerpt: snippet(text as NSString, from: matches[0].location))
    }
  }

  private static func metadata(_ query: String, row: HistoryRow) -> Self? {
    let tags: String
    switch row.kind {
    case .files: tags = tr("文件") + " files"
    case .text: tags = "文本 text" + " " + row.format.name
    case .capture: tags = "截图 图片 screenshot image"
    case .image: tags = "剪贴板图片 clipboard image"
    }
    guard
      tags.localizedCaseInsensitiveContains(query)
        || (row.kind.isImage
          && (row.dimensions.localizedCaseInsensitiveContains(query)
            || row.title.localizedCaseInsensitiveContains(query)))
        || row.source?.localizedCaseInsensitiveContains(query) == true
    else { return nil }
    return Self(rank: .metadata, ranges: [], excerpt: row.title)
  }

  private static func subsequence(_ query: String, in source: NSString) -> [NSRange]? {
    guard !query.isEmpty else { return nil }
    var parts: [NSRange] = []
    var start = 0
    for character in query {
      guard start < source.length, !Task.isCancelled else { return nil }
      let part = source.range(
        of: String(character), options: .caseInsensitive,
        range: NSRange(location: start, length: source.length - start))
      guard part.location != NSNotFound else { return nil }
      if !parts.isEmpty, start == part.location {
        parts[parts.count - 1].length += part.length
      } else {
        parts.append(part)
      }
      start = NSMaxRange(part)
    }
    return parts
  }

  private static func snippet(_ source: NSString, from start: Int) -> String {
    let range = NSRange(location: start, length: min(100, source.length - start))
    return source.substring(with: source.rangeOfComposedCharacterSequences(for: range))
  }

  func highlightedTitle() -> AttributedString {
    var title = AttributedString(excerpt)
    guard let start = ranges.first?.location else { return title }
    let length = excerpt.utf16.count
    for match in ranges {
      let offset = match.location - start
      if offset >= length { break }
      let local = NSRange(location: offset, length: min(length - offset, match.length))
      if let range = Range(local, in: title) {
        title[range].backgroundColor = Color.yellow.opacity(0.38)
      }
    }
    return title
  }
}

extension HistoryStore {
  nonisolated func search(
    _ query: String, in rows: [HistoryRow],
    partial: (@Sendable @MainActor ([String: HistoryMatch]) -> Void)? = nil
  ) async throws -> [String: HistoryMatch] {
    var hits = [String: HistoryMatch]()
    for row in rows {
      try Task.checkCancellation()
      if let match = HistoryMatch.literal(query, in: row.preview) { hits[row.id] = match }
    }
    let hasDeepSearch = rows.contains { $0.textLength > 65_536 }
    if !hits.isEmpty, hasDeepSearch || rows.count > 100 { await partial?(hits) }
    let remaining = rows.filter { $0.truncated && hits[$0.id] == nil }
    if !remaining.isEmpty {
      try Task.checkCancellation()
      let indexed = try await indexedHits(query)
      for row in remaining { hits[row.id] = indexed[row.id] }
      if !indexed.isEmpty, hasDeepSearch || rows.count > 100 { await partial?(hits) }
    }
    for row in rows where hits[row.id] == nil {
      try Task.checkCancellation()
      var text: String?
      if row.truncated {
        do { text = try await searchText(row) } catch HistoryError.missing { continue }
      }
      hits[row.id] = HistoryMatch.find(query, row: row, text: text)
    }
    return hits
  }
}

struct HistoryPage: Sendable {
  static let length = 16384
  let text: String
  let bounds: NSRange
  let total: Int
  let ranges: [NSRange]

  init(_ value: String, offset: Int, matches: [NSRange], fullLength: Int? = nil) {
    let source = value as NSString
    total = fullLength ?? source.length
    let start = min(max(0, offset), max(0, source.length - 1))
    let span = source.rangeOfComposedCharacterSequences(
      for: NSRange(location: start, length: min(Self.length, source.length - start)))
    bounds = span
    text = source.substring(with: span)
    ranges = matches.compactMap {
      let part = NSIntersectionRange($0, span)
      return part.length > 0
        ? NSRange(location: part.location - span.location, length: part.length) : nil
    }
  }
}

extension HistoryStore {
  func preview(_ row: HistoryRow, offset: Int?, matches: [NSRange]) throws -> HistoryPage {
    let anchor = matches.first?.location ?? 0
    let start = offset ?? (anchor < HistoryPage.length ? 0 : anchor - 512)
    if !row.truncated { return HistoryPage(row.preview, offset: start, matches: matches) }
    if start + HistoryPage.length < 65536 {
      return try HistoryPage(
        indexText(row.id), offset: start, matches: matches, fullLength: row.textLength)
    }
    return try HistoryPage(searchText(row), offset: start, matches: matches)
  }
}

private final class HistoryTextScroll: NSScrollView {
  var firstMatch: NSRange?
  override func layout() {
    super.layout()
    guard let firstMatch, contentSize.width > 0, contentSize.height > 0,
      let text = documentView as? NSTextView
    else { return }
    self.firstMatch = nil
    text.scrollRangeToVisible(firstMatch)
  }
}

struct MatchedHistoryText: NSViewRepresentable {
  let text: String
  let ranges: [NSRange]

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = HistoryTextScroll()
    scroll.hasVerticalScroller = true
    let view = NSTextView(frame: scroll.contentView.bounds)
    view.isVerticallyResizable = true
    view.isHorizontallyResizable = false
    view.maxSize = CGSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    view.autoresizingMask = [.width]
    view.textContainer?.containerSize = CGSize(
      width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
    view.textContainer?.widthTracksTextView = true
    scroll.documentView = view
    scroll.drawsBackground = false
    scroll.scrollerStyle = .overlay
    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.font = .preferredFont(forTextStyle: .body)
    view.textColor = .labelColor
    view.string = text
    if let storage = view.textStorage {
      storage.beginEditing()
      for range in ranges where NSMaxRange(range) <= storage.length {
        storage.addAttribute(
          .backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.38), range: range)
      }
      storage.endEditing()
    }
    scroll.firstMatch = ranges.first
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {}

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize?
  {
    proposal.replacingUnspecifiedDimensions()
  }
}
