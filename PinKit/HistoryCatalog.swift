import Foundation
import SQLite3

struct HistoryKey: Sendable {
  let id: String
  let kind: Clip.Kind
  let source: String?
  var star: Bool
  let deep: Bool
  let ascii: Bool

  init(id: String, kind: Clip.Kind, source: String?, star: Bool, length: Int, bytes: Int) {
    self.id = id
    self.kind = kind
    self.source = source
    self.star = star
    deep = (kind == .files || kind == .text) && length > HistoryText.indexLimit
    ascii = kind == .text && length == bytes
  }

  init(_ row: HistoryRow) {
    self.init(
      id: row.id, kind: row.kind, source: row.source, star: row.star, length: row.textLength,
      bytes: row.byteCount)
  }
}

struct HistoryRefinement {
  let query: String
  let hits: Set<String>

  func candidates(for next: String, in keys: [HistoryKey]) -> [HistoryKey] {
    guard !query.isEmpty, next.count > query.count, next.hasPrefix(query) else { return keys }
    // Only reuse a negative result when extending the query cannot change its character boundaries.
    if query.unicodeScalars.allSatisfy(HanQuery.isHan) {
      return keys.filter { hits.contains($0.id) }
    }
    guard query.utf8.count == query.utf16.count, next.utf8.count == next.utf16.count else {
      return keys
    }
    return keys.filter { !$0.ascii || hits.contains($0.id) }
  }
}

extension HistoryStore {
  static let pageCount = 100
  // Freeze identity and order for keyboard actions. Read summaries only for the requested page.
  func snapshot() throws -> (keys: [HistoryKey], rows: [HistoryRow]) {
    try pruneExpired()
    let db = try open()
    var keys = [HistoryKey]()
    try db.execute(
      """
      SELECT id,kind,source,star,textLength,size FROM clips ORDER BY updated DESC,seq DESC
      """
    ) { s in
      guard let kind = Clip.Kind(rawValue: Int(sqlite3_column_int(s, 1))) else {
        throw HistoryError.version
      }
      let source = string(s, 2)
      keys.append(
        HistoryKey(
          id: string(s, 0), kind: kind, source: source.isEmpty ? nil : source,
          star: sqlite3_column_int(s, 3) != 0,
          length: Int(sqlite3_column_int64(s, 4)), bytes: Int(sqlite3_column_int64(s, 5))))
    }
    return (keys, try page(keys.prefix(Self.pageCount).map(\.id)))
  }

  func page(_ ids: [String]) throws -> [HistoryRow] {
    try Task.checkCancellation()
    guard !ids.isEmpty else { return [] }
    var result = [HistoryRow]()
    for start in stride(from: 0, to: ids.count, by: Self.pageCount) {
      try Task.checkCancellation()
      let batch = ids[start...].prefix(Self.pageCount)
      let markers = Array(repeating: "?", count: batch.count).joined(separator: ",")
      let part = try readRows(
        "WHERE id IN (\(markers)) LIMIT \(Self.pageCount)", batch.map { .string($0) })
      let byID = Dictionary(uniqueKeysWithValues: part.map { ($0.id, $0) })
      result += batch.compactMap { byID[$0] }
    }
    return result
  }

  func hanIDs(_ han: HanQuery, exact: Bool) throws -> Set<String> {
    let db = try open()
    var ids = Set<String>()
    try db.withCancellation {
      try db.execute(
        """
        SELECT id FROM short_search JOIN clips ON clips.seq=short_search.rowid
        WHERE short_search MATCH ?
        """, [.string(exact ? han.term : han.characters)]
      ) { s in
        ids.insert(string(s, 0))
      }
    }
    return ids
  }

  nonisolated func pagedSearch(
    _ query: String, in keys: [HistoryKey],
    partial: @Sendable @MainActor ([String: HistoryMatch], [HistoryRow]) -> Void
  ) async throws -> [String: HistoryMatch] {
    try Task.checkCancellation()
    let first = try await page(keys.prefix(Self.pageCount).map(\.id))
    var hits = [String: HistoryMatch]()
    for row in first {
      hits[row.id] = HistoryMatch.literal(query, in: row.preview)
    }
    var displayed = !hits.isEmpty
    if displayed {
      try Task.checkCancellation()
      await partial(hits, first.filter { hits[$0.id] != nil })
    }
    let han = HanQuery(query)
    var searchKeys = keys
    if let han {
      let possible = try await hanIDs(han, exact: false)
      // Type names are searchable even when the text itself does not contain the keyword.
      let tags =
        ["截图 图片 screenshot image", "剪贴板图片 clipboard image", "文本 text", tr("文件")]
        + HistoryFormat.allCases.map(\.name)
      if !tags.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
        searchKeys = keys.filter {
          $0.deep || possible.contains($0.id)
            || $0.source?.localizedCaseInsensitiveContains(query) == true
        }
      }
    }
    let ids = Set(searchKeys.map(\.id))
    guard !ids.isEmpty else { return hits }
    try Task.checkCancellation()
    let indexed = try await indexedHits(
      query, candidates: ids.subtracting(hits.keys), includeSummaries: true)
    hits.merge(indexed) { existing, _ in existing }
    if !displayed && !indexed.isEmpty {
      let early = searchKeys.lazy.map(\.id).filter { hits[$0] != nil }.prefix(Self.pageCount)
      let visible = try await page(Array(early))
      try Task.checkCancellation()
      await partial(hits, visible)
      displayed = true
    }
    let remaining = searchKeys.map(\.id).filter { hits[$0] == nil }
    for start in stride(from: 0, to: remaining.count, by: Self.pageCount) {
      try Task.checkCancellation()
      let batch = try await page(Array(remaining[start...].prefix(Self.pageCount)))
      let found = try await search(query, in: batch, alreadyIndexed: true)
      hits.merge(found) { first, _ in first }
      if !displayed {
        let first = batch.filter { found[$0.id]?.rank == .literal }
        if !first.isEmpty {
          await partial(found, first)
          displayed = true
        }
      }
    }
    try Task.checkCancellation()
    return hits
  }
}
