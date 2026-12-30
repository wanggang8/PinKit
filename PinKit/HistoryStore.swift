import CoreGraphics
import CryptoKit
import Foundation
import SQLite3

struct HistoryRow: Identifiable, Sendable {
  let id: String
  let kind: Clip.Kind
  let preview: String
  let truncated: Bool
  let created: Date
  var title: String {
    switch kind {
    case .capture:
      tr(
        "截图 · %@",
        created.formatted(.dateTime.hour().minute().second().locale(LanguageSettings.locale)))
    case .image: tr("剪贴板图片")
    case .text, .files: preview
    }
  }
  let updated: Date
  let width: Int
  let height: Int
  let source: String?
  let format: HistoryFormat
  let textLength: Int
  let byteCount: Int
  var unavailable = false
  var star: Bool
  var dimensions: String { "\(width) × \(height)" }
}

enum HistoryError: LocalizedError {
  case database(Int32)
  case missing, capacity, version, invalidText, unavailable, restored
  var errorDescription: String? {
    switch self {
    case .database(let code): tr("历史数据库操作失败（SQLite %d）。", code)
    case .invalidText: tr("历史文字编码无效，无法读取。")
    case .restored: tr("原始内容已恢复，请重新打开历史。")
    case .unavailable: tr("这条记录的原始内容缺失或损坏。")
    case .missing: tr("记录已失效，请重新打开历史。")
    case .capacity: tr("历史空间不足，请移除大图或取消部分收藏。")
    case .version: tr("历史库来自更高版本，请使用兼容版本打开。")
    }
  }
}

private struct Content {
  var width = 0
  var height = 0
  let pixels: Data
  let digest: Data

  init(_ clip: Clip) throws {
    if !clip.kind.isImage {
      pixels = clip.data
    } else {
      let image = try clip.image()
      width = image.width
      height = image.height
      guard let context = Renderer.bitmap(width: width, height: height), let memory = context.data
      else { throw CaptureError.render }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      // Keep the bitmap alive for the comparison without copying the full frame.
      pixels = Data(
        bytesNoCopy: memory, count: context.bytesPerRow * height,
        deallocator: .custom { [context] _, _ in withExtendedLifetime(context) {} })
    }
    digest = Data(SHA256.hash(data: pixels))
  }
}

actor HistoryStore {
  struct Entry: Sendable {
    let id: String
    let clip: Clip
    let updated: Date
    let star: Bool
  }
  let url: URL?
  private let reader: HistoryReader?
  private let assets: HistoryAssets?
  private var maxCount: Int
  private(set) var maxBytes: Int
  private var days: Int
  private var connection: HistoryDatabase?
  private var staged: [String] = []
  private var recentImage: (id: String, size: Int)?

  init(url: URL?, maxCount: Int = 1000, maxBytes: Int = 500 * 1024 * 1024, days: Int = 30) {
    self.url = url
    self.assets = url.map(HistoryAssets.init)
    self.reader = url.map(HistoryReader.init)
    self.maxCount = maxCount
    self.maxBytes = maxBytes
    self.days = days
  }

  func open() throws -> HistoryDatabase {
    if let connection { return connection }
    if let url {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    let db = try HistoryDatabase(url?.path ?? ":memory:")
    var version = 0
    try db.execute("PRAGMA user_version") { version = Int(sqlite3_column_int($0, 0)) }
    guard version == 0 || version == 2 || version == 3 else { throw HistoryError.version }
    if url != nil {
      if try db.scalar("PRAGMA auto_vacuum") != 1 {
        try db.execute("PRAGMA auto_vacuum=FULL")
        if version == 2 { try db.execute("VACUUM") }
      }
      try db.execute("PRAGMA journal_mode=WAL")
      try db.execute("PRAGMA journal_size_limit=0")
    }
    try db.execute("PRAGMA foreign_keys=ON")
    try db.execute("PRAGMA secure_delete=ON")
    try transaction(on: db) { db in
      if version == 0 {
        try db.execute(
          """
          CREATE TABLE clips(
            seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, kind INTEGER NOT NULL,
            created REAL NOT NULL, updated REAL NOT NULL, star INTEGER NOT NULL,
            width INTEGER NOT NULL, height INTEGER NOT NULL, digest BLOB NOT NULL,
            size INTEGER NOT NULL, asset TEXT NOT NULL, preview TEXT NOT NULL,
            truncated INTEGER NOT NULL, source TEXT NOT NULL, format INTEGER NOT NULL, textLength INTEGER NOT NULL)
          """)
        try db.execute("CREATE INDEX by_content ON clips(digest,width,height)")
        try db.execute("CREATE INDEX by_recency ON clips(updated,seq)")
        try db.execute("CREATE INDEX by_size ON clips(size)")
        try db.execute(
          """
          CREATE TABLE bodies(seq INTEGER PRIMARY KEY REFERENCES clips(seq) ON DELETE CASCADE,
            payload BLOB NOT NULL)
          """)
        try db.execute("CREATE VIRTUAL TABLE clip_search USING fts5(body,tokenize='trigram')")
        try db.execute("CREATE TABLE retired(asset TEXT PRIMARY KEY)")
        try db.execute(
          """
          CREATE TRIGGER remove_content AFTER DELETE ON clips BEGIN
            DELETE FROM clip_search WHERE rowid=old.seq;
            INSERT INTO retired SELECT old.asset WHERE old.asset!='';
          END
          """)

      }
      try db.execute(
        """
        CREATE TABLE IF NOT EXISTS body_offsets(
          seq INTEGER NOT NULL REFERENCES clips(seq) ON DELETE CASCADE,
          units INTEGER NOT NULL, bytes INTEGER NOT NULL, PRIMARY KEY(seq,units)) WITHOUT ROWID
        """)
      if version < 3 {
        try db.execute(
          "CREATE VIRTUAL TABLE short_search USING fts5(terms,tokenize='ascii',detail=none,columnsize=0)"
        )
        try db.execute(
          "CREATE TABLE image_sizes(seq INTEGER PRIMARY KEY REFERENCES clips(seq) ON DELETE CASCADE, bytes INTEGER NOT NULL)"
        )
        try db.execute(
          "CREATE TRIGGER remove_short AFTER DELETE ON clips BEGIN DELETE FROM short_search WHERE rowid=old.seq; END"
        )
        try db.execute(
          "CREATE INDEX by_directory ON clips(updated,seq,id,kind,source,star,textLength,size)")
        if version == 2 { try db.reindex(assets: assets) }
        try db.execute("PRAGMA user_version=3")
      }
      // Older indexes only stored a prefix. Only reuse text explicitly known to be complete.
      try db.execute(
        "CREATE TABLE IF NOT EXISTS complete_ocr(seq INTEGER PRIMARY KEY REFERENCES clips(seq) ON DELETE CASCADE)"
      )
      if let assets {
        var live = Set<String>()
        try db.execute("SELECT asset FROM clips WHERE asset!=''") { live.insert(string($0, 0)) }
        try assets.collect(except: live)
      }
    }
    connection = db
    return db
  }

  private func transaction<T>(on db: HistoryDatabase, _ work: (HistoryDatabase) throws -> T) throws
    -> T
  {
    try db.execute("BEGIN IMMEDIATE")
    var removed: [String] = []
    let result: T
    do {
      result = try work(db)
      try db.execute("SELECT asset FROM retired") { removed.append(string($0, 0)) }
      if !removed.isEmpty { try db.execute("DELETE FROM retired") }
      try Task.checkCancellation()
      try db.execute("COMMIT")
    } catch {
      defer { staged.removeAll() }
      if db.inTransaction { try db.execute("ROLLBACK") }
      try assets?.remove(staged)
      try reduceJournal(db)
      throw error
    }
    staged.removeAll()
    try assets?.remove(removed)
    try reduceJournal(db)
    return result
  }

  func string(_ statement: OpaquePointer, _ index: Int32) -> String {
    guard let p = sqlite3_column_text(statement, index) else { return "" }
    return String(
      decoding: UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(statement, index))),
      as: UTF8.self)
  }

  func configure(_ limits: HistoryLimits) throws {
    guard limits.valid else { throw HistoryError.capacity }
    let prior = (maxCount, maxBytes, days)
    (maxCount, maxBytes, days) = (limits.count, limits.bytes, limits.days)
    do {
      try transaction(on: open()) { db in
        try expire(db)
        try makeRoom(db, bytes: 0, evict: true, adding: 0)
        try enforceBudget(db, evict: true)
      }
    } catch {
      (maxCount, maxBytes, days) = prior
      throw error
    }
  }

  private func expire(_ db: HistoryDatabase) throws {
    guard days > 0 else { return }
    try db.execute(
      "DELETE FROM clips WHERE star=0 AND updated<?",
      [.time(Date().addingTimeInterval(-Double(days) * 86400))])
  }

  func pruneExpired() throws {
    if days > 0 { try transaction(on: open()) { try expire($0) } }
  }

  func list() throws -> [HistoryRow] {
    try pruneExpired()
    return try readRows("ORDER BY updated DESC,seq DESC", [])
  }

  func readRows(_ suffix: String, _ parameters: [HistoryValue]) throws -> [HistoryRow] {
    var rows: [HistoryRow] = []
    try open().execute(
      """
      SELECT id,kind,created,updated,star,width,height,preview,truncated,source,format,textLength,size,asset
      FROM clips \(suffix)
      """, parameters
    ) { s in
      guard let kind = Clip.Kind(rawValue: Int(sqlite3_column_int(s, 1))),
        let format = HistoryFormat(rawValue: Int(sqlite3_column_int(s, 10)))
      else { throw HistoryError.version }
      let source = string(s, 9)
      let bytes = Int(sqlite3_column_int64(s, 12))
      let length = Int(sqlite3_column_int64(s, 11))
      let unavailable: Bool
      if kind.isImage {
        unavailable = assets.map { !$0.hasOriginal(string(s, 13), bytes: bytes) } ?? false
      } else {
        unavailable = length == 0
      }
      rows.append(
        HistoryRow(
          id: string(s, 0), kind: kind, preview: string(s, 7),
          truncated: sqlite3_column_int(s, 8) != 0,
          created: Date(timeIntervalSince1970: sqlite3_column_double(s, 2)),
          updated: Date(timeIntervalSince1970: sqlite3_column_double(s, 3)),
          width: Int(sqlite3_column_int(s, 5)), height: Int(sqlite3_column_int(s, 6)),
          source: source.isEmpty ? nil : source, format: format,
          textLength: length, byteCount: bytes, unavailable: unavailable,
          star: sqlite3_column_int(s, 4) != 0))
    }
    return rows
  }

  func clip(_ id: String) throws -> Clip {
    let clip = try entry(id, in: open()).clip
    if clip.kind.isImage { recentImage = (id, clip.data.count) }
    return clip
  }

  private func entry(_ id: String, in db: HistoryDatabase) throws -> Entry {
    var result: Entry?
    try db.execute(
      """
      SELECT kind,created,updated,star,source,asset,payload,
        CASE WHEN kind IN (1,2) THEN (SELECT body FROM clip_search WHERE rowid=c.seq) END,size,textLength,
        EXISTS(SELECT 1 FROM complete_ocr WHERE seq=c.seq)
      FROM clips c LEFT JOIN bodies USING(seq) WHERE id=?
      """, [.string(id)]
    ) { s in
      guard let kind = Clip.Kind(rawValue: Int(sqlite3_column_int(s, 0))) else {
        throw HistoryError.version
      }
      let data: Data
      if kind.isImage, let assets {
        data = try assets.original(string(s, 5), bytes: Int(sqlite3_column_int64(s, 8)))
      } else {
        guard kind.isImage || sqlite3_column_int64(s, 9) > 0, let p = sqlite3_column_blob(s, 6)
        else { throw HistoryError.unavailable }
        data = Data(bytes: p, count: Int(sqlite3_column_bytes(s, 6)))
      }
      let source = string(s, 4)
      let recognized = string(s, 7)
      let clip = Clip(
        kind: kind, data: data, created: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)),
        source: source.isEmpty ? nil : source, recognized: recognized.isEmpty ? nil : recognized,
        hasFullRecognition: sqlite3_column_int(s, 10) != 0)
      result = Entry(
        id: id, clip: clip, updated: Date(timeIntervalSince1970: sqlite3_column_double(s, 2)),
        star: sqlite3_column_int(s, 3) != 0)
    }
    guard let result else { throw HistoryError.missing }
    return result
  }

  func thumbnail(_ id: String, size: Int) throws -> CGImage {
    try Task.checkCancellation()
    guard let assets else { return try clip(id).image(maxSize: size) }
    let db = try open()
    var record: (seq: Int, key: String, bytes: Int)?
    try db.execute("SELECT seq,asset,size FROM clips WHERE id=? AND asset!=''", [.string(id)]) {
      record = (Int(sqlite3_column_int64($0, 0)), string($0, 1), Int(sqlite3_column_int64($0, 2)))
    }
    guard let record else { throw HistoryError.missing }
    let preview = try assets.preview(record.key, bytes: record.bytes, size: size)
    if preview.repaired {
      try db.registerImage(seq: record.seq, bytes: assets.diskBytes(record.key))
    }
    return preview.image
  }

  func discardUnavailable(_ row: HistoryRow) throws {
    guard row.unavailable else { throw HistoryError.missing }
    try transaction(on: open()) { db in
      do { _ = try entry(row.id, in: db) } catch HistoryError.unavailable {
        try db.execute("DELETE FROM clips WHERE id=?", [.string(row.id)])
        return
      }
      throw HistoryError.restored
    }
  }

  private func makeRoom(_ db: HistoryDatabase, bytes: Int, evict: Bool, adding: Int = 1) throws {
    let over = try db.scalar("SELECT count(*) FROM clips") + adding - maxCount
    if over > 0 {
      guard evict else { throw HistoryError.capacity }
      try db.retire(over)
    }
    guard url == nil else { return }
    var excess = try db.scalar("SELECT coalesce(sum(size),0) FROM clips") + bytes - maxBytes
    guard excess > 0 else { return }
    guard evict else { throw HistoryError.capacity }
    var victims = 0
    try db.execute("SELECT size FROM clips WHERE star=0 ORDER BY updated,seq") { s in
      if excess > 0 {
        victims += 1
        excess -= Int(sqlite3_column_int64(s, 0))
      }
    }
    guard excess <= 0 else { throw HistoryError.capacity }
    try db.retire(victims)
  }

  @discardableResult
  func record(_ value: Clip, allowCaptures: Bool = true) throws -> String? {
    guard value.canRecord, !value.data.isEmpty, allowCaptures || value.kind != .capture else {
      return nil
    }
    guard value.data.count <= (url == nil ? maxBytes : maxBytes - journalReserve) else {
      throw HistoryError.capacity
    }
    try Task.checkCancellation()
    if value.kind.isImage, let recentImage, recentImage.size == value.data.count {
      let reused = try transaction(on: open()) { db in
        let existing: Entry
        do { existing = try entry(recentImage.id, in: db) } catch HistoryError.missing {
          return false
        } catch HistoryError.unavailable {
          return false
        }
        guard existing.clip.kind == value.kind, existing.clip.data == value.data else {
          return false
        }
        try db.execute(
          "UPDATE clips SET updated=?,source=? WHERE id=?",
          [
            .time(Date()), .string(value.source ?? existing.clip.source ?? ""),
            .string(existing.id),
          ])
        return true
      }
      if reused { return recentImage.id }
    }
    let content = try Content(value)
    let recorded = try transaction(on: open()) { db -> String? in
      try expire(db)
      var matches: [String] = []
      try db.execute(
        "SELECT id FROM clips WHERE digest=? AND width=? AND height=?"
          + (value.kind.isImage ? "" : " AND textLength>0 AND kind=\(value.kind.rawValue)"),
        [.bytes(content.digest), .number(content.width), .number(content.height)]
      ) { matches.append(string($0, 0)) }
      for id in matches {
        if value.kind == .text {
          guard try db.withText(id, { try $0.equals(value.data) }) else { continue }
          try db.execute(
            "UPDATE clips SET updated=?,source=coalesce(nullif(?,''),source) WHERE id=?",
            [.time(Date()), .string(value.source ?? ""), .string(id)])
          return id
        }
        let existing: Entry
        do { existing = try entry(id, in: db) } catch HistoryError.unavailable { continue }
        let old = existing.clip
        guard old.kind == value.kind || (old.kind.isImage && value.kind.isImage) else { continue }
        if try old.data != value.data && Content(old).pixels != content.pixels { continue }
        guard old.kind != .capture || allowCaptures else { return nil }
        if value.kind == .capture && (old.kind != .capture || old.data != value.data) {
          try db.execute("DELETE FROM clips WHERE id=?", [.string(id)])
          var replacement = value
          if old.kind == .capture { replacement.created = old.created }
          try insert(
            Entry(id: id, clip: replacement, updated: Date(), star: existing.star),
            content: content, into: db, evict: true)
        } else {
          try db.execute(
            "UPDATE clips SET updated=?,source=? WHERE id=?",
            [.time(Date()), .string(value.source ?? old.source ?? ""), .string(id)])
        }
        return id
      }
      let id = UUID().uuidString
      try insert(
        Entry(id: id, clip: value, updated: Date(), star: false), content: content, into: db,
        evict: true)
      return id
    }
    if let recorded, value.kind.isImage { recentImage = (recorded, value.data.count) }
    return recorded
  }

  private func insert(_ item: Entry, content: Content, into db: HistoryDatabase, evict: Bool) throws
  {
    let clip = item.clip
    try makeRoom(db, bytes: clip.data.count, evict: evict)
    var key = ""
    if clip.kind.isImage, let assets {
      key = UUID().uuidString
      staged.append(key)
      try assets.write(clip, key: key)
    }
    let info = try HistoryTextInfo.prepare(clip)
    let format = clip.kind == .text ? HistoryFormat.classify(info.prefix) : .plain
    try db.execute(
      """
      INSERT INTO clips(id,kind,created,updated,star,width,height,digest,size,asset,preview,truncated,source,format,textLength)
      VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      """,
      [
        .string(item.id), .number(clip.kind.rawValue), .time(clip.created), .time(item.updated),
        .number(item.star ? 1 : 0), .number(content.width), .number(content.height),
        .bytes(content.digest),
        .number(clip.data.count), .string(key), .string(info.summary),
        .number(info.summary.utf16.count < info.length ? 1 : 0),
        .string(clip.source ?? ""), .number(format.rawValue), .number(info.length),
      ])
    let seq = db.lastID
    if key.isEmpty {
      try db.insertBody(clip.data, seq: seq)
    } else if let assets {
      try db.registerImage(seq: seq, bytes: assets.diskBytes(key))
    }
    try db.index(info, seq: seq)
    try enforceBudget(db, keeping: seq, evict: evict)
  }

  func indexCapture(_ id: String, text: String) throws {
    try transaction(on: open()) { db in
      var seq: Int?
      try db.execute(
        "SELECT seq FROM clips WHERE id=? AND kind=?",
        [.string(id), .number(Clip.Kind.capture.rawValue)]
      ) {
        seq = Int(sqlite3_column_int64($0, 0))
      }
      guard let seq else { return }
      let info = HistoryTextInfo(text, limited: true)
      try db.updateIndex(info, seq: seq)
      try db.execute("DELETE FROM complete_ocr WHERE seq=?", [.number(seq)])
      if !text.isEmpty && info.prefix.utf8.elementsEqual(text.utf8) {
        try db.execute("INSERT INTO complete_ocr VALUES (?)", [.number(seq)])
      }
      try enforceBudget(db, keeping: seq, evict: false)
    }
  }

  func indexedHits(_ query: String, candidates: Set<String>? = nil, includeSummaries: Bool = false)
    throws -> [String: HistoryMatch]
  {
    let table: String
    let phrase: String
    if let han = HanQuery(query) {
      table = "short_search"
      phrase = han.term
    } else {
      guard query.utf8.count <= 512, query.unicodeScalars.count >= 3, !query.utf8.contains(0) else {
        return [:]
      }
      table = "clip_search"
      phrase = "\"" + query.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    var hits: [String: HistoryMatch] = [:]
    try open().readCancellable(
      """
      SELECT id,(SELECT body FROM clip_search WHERE rowid=clips.seq)
      FROM \(table) JOIN clips ON clips.seq=\(table).rowid
      WHERE \(table) MATCH ? \(includeSummaries ? "" : "AND truncated=1")
      """, [.string(phrase)]
    ) { s in
      try Task.checkCancellation()
      let id = string(s, 0)
      guard candidates?.contains(id) != false else { return }
      hits[id] = HistoryMatch.literal(query, in: string(s, 1))
    }
    return hits
  }

  func deepMatch(_ row: HistoryRow, initial: HistoryTextScanner) async throws -> HistoryMatch? {
    if let reader {
      let result: HistoryMatch?
      do { result = try await reader.match(row, initial: initial) } catch {
        try reduceJournal(open())
        throw error
      }
      try reduceJournal(open())
      return result
    }
    return try open().matchBody(row, initial: initial)
  }

  func textPage(_ row: HistoryRow, start: Int, end: Int, matches: [NSRange]) throws -> HistoryPage {
    let position = try textPosition(row, near: start)
    return try open().withText(row.id) { blob in
      try blob.page(row, from: position, start: start, end: end, matches: matches)
    }
  }

  func textPosition(_ row: HistoryRow, near offset: Int) throws -> (units: Int, bytes: Int) {
    if row.byteCount == row.textLength {
      let start = max(0, offset - 1)
      return (start, start)
    }
    var position = (0, 0)
    try open().execute(
      """
      SELECT units,bytes FROM body_offsets WHERE seq=(SELECT seq FROM clips WHERE id=?)
        AND units<=? ORDER BY units DESC LIMIT 1
      """, [.string(row.id), .number(offset)]
    ) { s in
      position = (Int(sqlite3_column_int64(s, 0)), Int(sqlite3_column_int64(s, 1)))
    }
    return position
  }

  func indexedContent(_ row: HistoryRow) throws -> String {
    if row.kind == .files { return try clip(row.id).searchableText }
    return try indexText(row.id)
  }

  func indexText(_ id: String) throws -> String {
    var text: String?
    try open().execute(
      "SELECT body FROM clip_search JOIN clips c ON c.seq=clip_search.rowid WHERE c.id=?",
      [.string(id)]
    ) { text = string($0, 0) }
    guard let text else { throw HistoryError.missing }
    return text
  }

  func star(_ row: HistoryRow) throws {
    let db = try open()
    try db.execute(
      "UPDATE clips SET star=? WHERE id=?", [.number(row.star ? 0 : 1), .string(row.id)])
    if db.affected == 0 { throw HistoryError.missing }
  }

  func remove(_ row: HistoryRow) throws -> Entry {
    return try transaction(on: open()) { db in
      try Task.checkCancellation()
      let saved = try entry(row.id, in: db)
      try db.execute("DELETE FROM clips WHERE id=?", [.string(row.id)])
      try Task.checkCancellation()
      return saved
    }
  }

  func restore(_ removed: Entry) throws {
    let content = try Content(removed.clip)
    try transaction(on: open()) { db in
      var duplicate = false
      try db.execute(
        "SELECT id FROM clips WHERE digest=? AND width=? AND height=?",
        [.bytes(content.digest), .number(content.width), .number(content.height)]
      ) { _ in duplicate = true }
      if duplicate { throw HistoryError.capacity }
      try insert(removed, content: content, into: db, evict: false)
    }
  }

  func clear(keepingStars: Bool = false) throws {
    let db = try open()
    try transaction(on: db) {
      try $0.execute(keepingStars ? "DELETE FROM clips WHERE star=0" : "DELETE FROM clips")
      try $0.compactIndexes()
    }
    try reduceJournal(db, force: true)
  }
}
