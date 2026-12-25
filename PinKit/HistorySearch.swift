import AppKit
import SwiftUI

struct HistoryMatch: Sendable {
  enum Rank: Int, CaseIterable { case literal, subsequence, metadata }
  let rank: Rank
  let ranges: [NSRange]
  let excerpt: String

  static func find(_ query: String, row: HistoryRow, text: String? = nil) -> Self? {
    let source = (text ?? row.title) as NSString
    let literal = source.range(of: query, options: .caseInsensitive)
    if literal.location != NSNotFound {
      return Self(
        rank: row.kind == .text ? .literal : .metadata, ranges: [literal],
        excerpt: snippet(source, from: literal.location))
    }
    if row.kind == .text, let parts = subsequence(query, in: source) {
      return Self(
        rank: .subsequence, ranges: parts, excerpt: snippet(source, from: parts[0].location))
    }
    let tags: String
    switch row.kind {
    case .text: tags = "文本 text"
    case .capture: tags = "截图 图片 screenshot image"
    case .image: tags = "剪贴板图片 clipboard image"
    }
    guard
      tags.localizedCaseInsensitiveContains(query)
        || row.kind != .text && row.dimensions.localizedCaseInsensitiveContains(query)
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
  nonisolated func search(_ query: String, in rows: [HistoryRow]) async throws -> [String:
    HistoryMatch]
  {
    var hits: [String: HistoryMatch] = [:]
    for row in rows {
      try Task.checkCancellation()
      var text: String?
      if row.truncated {
        do {
          text = try await clip(row.id).text
        } catch HistoryError.missing { continue }
      }
      hits[row.id] = HistoryMatch.find(query, row: row, text: text)
    }
    return hits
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
