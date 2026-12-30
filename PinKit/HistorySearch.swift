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
    if let hit = literal(query, in: value) { return hit }
    let source = value as NSString
    if !value.isEmpty, let parts = subsequence(query, in: source) {
      return Self(
        rank: .subsequence, ranges: parts, excerpt: snippet(source, from: parts[0].location))
    }
    return metadata(query, row: row)
  }

  static func metadata(_ query: String, row: HistoryRow) -> Self? {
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

  static func snippet(_ source: NSString, from start: Int) -> String {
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
    _ query: String, in rows: [HistoryRow], alreadyIndexed: Bool = false,
    partial: (@Sendable @MainActor ([String: HistoryMatch]) -> Void)? = nil
  ) async throws -> [String: HistoryMatch] {
    var hits = [String: HistoryMatch]()
    for row in rows {
      try Task.checkCancellation()
      if let match = HistoryMatch.literal(query, in: row.preview) { hits[row.id] = match }
    }
    let hasDeepSearch = rows.contains { $0.kind == .text && $0.textLength > HistoryText.indexLimit }
    let short = query.unicodeScalars.prefix(3).count < 3
    if !hits.isEmpty, hasDeepSearch || rows.count > 100 { await partial?(hits) }
    let remaining = rows.filter { $0.truncated && hits[$0.id] == nil }
    if !alreadyIndexed && !remaining.isEmpty {
      try Task.checkCancellation()
      let indexed = try await indexedHits(query, candidates: Set(remaining.map(\.id)))
      hits.merge(indexed) { existing, _ in existing }
      if !indexed.isEmpty, hasDeepSearch || rows.count > 100 { await partial?(hits) }
    }
    var deep = [HistoryRow]()
    var newLiterals = false
    for row in rows where hits[row.id] == nil {
      try Task.checkCancellation()
      if row.kind == .text && row.textLength > HistoryText.indexLimit {
        if short && HanQuery(query) == nil {
          do {
            let prefix = try await indexText(row.id)
            if let hit = HistoryMatch.literal(query, in: prefix) {
              hits[row.id] = hit
              newLiterals = true
              continue
            }
          } catch HistoryError.missing { continue }
        }
        deep.append(row)
        continue
      }
      var text: String?
      if row.truncated {
        do {
          text = try await indexedContent(row)
        } catch HistoryError.missing { continue }
      }
      hits[row.id] = HistoryMatch.find(query, row: row, text: text)
      if hits[row.id]?.rank == .literal { newLiterals = true }
    }
    if !deep.isEmpty, newLiterals { await partial?(hits.filter { $0.value.rank == .literal }) }
    if !deep.isEmpty {
      let initial = HistoryTextScanner(query)
      var needsFirstHit = !hits.values.contains { $0.rank == .literal }
      for row in deep {
        do { hits[row.id] = try await deepMatch(row, initial: initial) } catch HistoryError.missing
        {
          continue
        }
        try Task.checkCancellation()
        if needsFirstHit, let hit = hits[row.id], hit.rank == .literal, row.id != deep.last?.id {
          await partial?([row.id: hit])
          needsFirstHit = false
        }
      }
    }
    try Task.checkCancellation()
    return hits
  }
}

struct HistoryPage: Sendable {
  static let length = 16384
  let text: String
  let bounds: NSRange
  let total: Int
  let ranges: [NSRange]

  init(
    _ value: String, offset: Int, end: Int, matches: [NSRange], base: Int = 0,
    fullLength: Int? = nil
  ) {
    total = fullLength ?? value.utf16.count
    let lower = HistoryText.boundary(offset - base, in: value)
    let upper = HistoryText.boundary(end - base, in: value)
    let span = NSRange(lower..<upper, in: value)
    let absolute = NSRange(location: base + span.location, length: span.length)
    bounds = absolute
    text = String(value[lower..<upper])
    ranges = matches.compactMap {
      let part = NSIntersectionRange($0, absolute)
      return part.length > 0
        ? NSRange(location: part.location - absolute.location, length: part.length) : nil
    }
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
