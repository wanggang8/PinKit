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
  var star: Bool
  var dimensions: String { "\(width) × \(height)" }
}

enum HistoryError: LocalizedError {
  case database(Int32)
  case missing, capacity, version
  var errorDescription: String? {
    switch self {
    case .database(let code): tr("历史数据库操作失败（SQLite %d）。", code)
    case .missing: tr("记录已失效，请重新打开历史。")
    case .capacity: tr("历史空间不足，请移除大图或取消部分收藏。")
    case .version: tr("历史库来自更高版本，请使用兼容版本打开。")
    }
  }
}

private enum Value {
  case string(String)
  case number(Int)
  case time(Date)
  case bytes(Data)
}

private final class Database {
  private let handle: OpaquePointer
  init(_ path: String) throws {
    var db: OpaquePointer?
    let status = sqlite3_open(path, &db)
    guard status == SQLITE_OK, let db else {
      sqlite3_close(db)
      throw HistoryError.database(status)
    }
    handle = db
  }
  deinit { sqlite3_close(handle) }

  var affected: Int32 { sqlite3_changes(handle) }

  func execute(
    _ sql: String, _ values: [Value] = [], row: (OpaquePointer) throws -> Void = { _ in }
  ) throws {
    var raw: OpaquePointer?
    let code = sqlite3_prepare_v2(handle, sql, -1, &raw, nil)
    guard code == SQLITE_OK, let statement = raw else { throw HistoryError.database(code) }
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (index, value) in values.enumerated() {
      let i = Int32(index + 1)
      let rc: Int32
      switch value {
      case .string(let s): rc = sqlite3_bind_text(statement, i, s, Int32(s.utf8.count), transient)
      case .number(let n): rc = sqlite3_bind_int64(statement, i, Int64(n))
      case .time(let date): rc = sqlite3_bind_double(statement, i, date.timeIntervalSince1970)
      case .bytes(let bytes):
        rc = bytes.withUnsafeBytes {
          sqlite3_bind_blob(statement, i, $0.baseAddress, Int32($0.count), transient)
        }
      }
      guard rc == SQLITE_OK else { throw HistoryError.database(rc) }
    }
    while true {
      let rc = sqlite3_step(statement)
      if rc == SQLITE_DONE { return }
      guard rc == SQLITE_ROW else { throw HistoryError.database(rc) }
      try row(statement)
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
  private let url: URL?
  private let assets: HistoryAssets?
  private var maxCount: Int
  private var maxBytes: Int
  private var days: Int
  private var connection: Database?
  private var staged: [String] = []
  private var recentImage: (id: String, size: Int)?

  init(url: URL?, maxCount: Int = 1000, maxBytes: Int = 500 * 1024 * 1024, days: Int = 30) {
    self.url = url
    self.assets = url.map(HistoryAssets.init)
    self.maxCount = maxCount
    self.maxBytes = maxBytes
    self.days = days
  }

  private func open() throws -> Database {
    if let connection { return connection }
    if let url {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    let db = try Database(url?.path ?? ":memory:")
    var version = 0
    try db.execute("PRAGMA user_version") { version = Int(sqlite3_column_int($0, 0)) }
    guard version == 0 || version == 2 else { throw HistoryError.version }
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
        try db.execute("PRAGMA user_version=2")
      }
      if let assets {
        var live = Set<String>()
        try db.execute("SELECT asset FROM clips WHERE asset!=''") { live.insert(string($0, 0)) }
        try assets.collect(except: live)
      }
    }
    connection = db
    return db
  }

  private func transaction<T>(on db: Database, _ work: (Database) throws -> T) throws -> T {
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
      try db.execute("ROLLBACK")
      defer { staged.removeAll() }
      try assets?.remove(staged)
      throw error
    }
    staged.removeAll()
    try assets?.remove(removed)
    return result
  }

  private func string(_ statement: OpaquePointer, _ index: Int32) -> String {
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
      }
    } catch {
      (maxCount, maxBytes, days) = prior
      throw error
    }
  }

  private func expire(_ db: Database) throws {
    guard days > 0 else { return }
    try db.execute(
      "DELETE FROM clips WHERE star=0 AND updated<?",
      [.time(Date().addingTimeInterval(-Double(days) * 86400))])
  }

  func list() throws -> [HistoryRow] {
    let db = try open()
    if days > 0 { try transaction(on: db) { try expire($0) } }
    var rows: [HistoryRow] = []
    try db.execute(
      """
      SELECT id,kind,created,updated,star,width,height,preview,truncated,source,format,textLength
      FROM clips ORDER BY updated DESC,seq DESC
      """
    ) { s in
      guard let kind = Clip.Kind(rawValue: Int(sqlite3_column_int(s, 1))),
        let format = HistoryFormat(rawValue: Int(sqlite3_column_int(s, 10)))
      else { throw HistoryError.version }
      let source = string(s, 9)
      rows.append(
        HistoryRow(
          id: string(s, 0), kind: kind, preview: string(s, 7),
          truncated: sqlite3_column_int(s, 8) != 0,
          created: Date(timeIntervalSince1970: sqlite3_column_double(s, 2)),
          updated: Date(timeIntervalSince1970: sqlite3_column_double(s, 3)),
          width: Int(sqlite3_column_int(s, 5)), height: Int(sqlite3_column_int(s, 6)),
          source: source.isEmpty ? nil : source, format: format,
          textLength: Int(sqlite3_column_int64(s, 11)), star: sqlite3_column_int(s, 4) != 0))
    }
    return rows
  }

  func clip(_ id: String) throws -> Clip {
    let clip = try entry(id, in: open()).clip
    if clip.kind.isImage { recentImage = (id, clip.data.count) }
    return clip
  }

  private func entry(_ id: String, in db: Database) throws -> Entry {
    var result: Entry?
    try db.execute(
      """
      SELECT kind,created,updated,star,source,asset,payload,
        CASE WHEN kind IN (1,2) THEN (SELECT body FROM clip_search WHERE rowid=c.seq) END
      FROM clips c LEFT JOIN bodies USING(seq) WHERE id=?
      """, [.string(id)]
    ) { s in
      guard let kind = Clip.Kind(rawValue: Int(sqlite3_column_int(s, 0))) else {
        throw HistoryError.version
      }
      let data: Data
      if kind.isImage, let assets {
        data = try assets.read(string(s, 5))
      } else {
        guard let p = sqlite3_column_blob(s, 6) else { throw HistoryError.version }
        data = Data(bytes: p, count: Int(sqlite3_column_bytes(s, 6)))
      }
      let source = string(s, 4)
      let recognized = string(s, 7)
      let clip = Clip(
        kind: kind, data: data, created: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)),
        source: source.isEmpty ? nil : source, recognized: recognized.isEmpty ? nil : recognized)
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
    var key: String?
    try open().execute("SELECT asset FROM clips WHERE id=? AND asset!=''", [.string(id)]) {
      key = string($0, 0)
    }
    guard let key else { throw HistoryError.missing }
    return try Clip(kind: .image, data: assets.read(key, size: size)).image(maxSize: size)
  }

  private func makeRoom(_ db: Database, bytes: Int, evict: Bool, adding: Int = 1) throws {
    var count = adding
    var total = bytes
    try db.execute("SELECT count(*),coalesce(sum(size),0) FROM clips") { s in
      count += Int(sqlite3_column_int(s, 0))
      total += Int(sqlite3_column_int64(s, 1))
    }
    guard count > maxCount || total > maxBytes else { return }
    guard evict else { throw HistoryError.capacity }
    var victims = [Int]()
    try db.execute("SELECT seq,size FROM clips WHERE star=0 ORDER BY updated,seq") { s in
      if count > maxCount || total > maxBytes {
        victims.append(Int(sqlite3_column_int64(s, 0)))
        total -= Int(sqlite3_column_int64(s, 1))
        count -= 1
      }
    }
    guard count <= maxCount && total <= maxBytes else { throw HistoryError.capacity }
    for seq in victims { try db.execute("DELETE FROM clips WHERE seq=?", [.number(seq)]) }
  }

  @discardableResult
  func record(_ value: Clip, allowCaptures: Bool = true) throws -> String? {
    guard value.canRecord, !value.data.isEmpty, allowCaptures || value.kind != .capture else {
      return nil
    }
    guard value.data.count <= maxBytes else { throw HistoryError.capacity }
    try Task.checkCancellation()
    if value.kind.isImage, let recentImage, recentImage.size == value.data.count {
      let reused = try transaction(on: open()) { db in
        let existing: Entry
        do { existing = try entry(recentImage.id, in: db) } catch HistoryError.missing {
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
        "SELECT id FROM clips WHERE digest=? AND width=? AND height=?",
        [.bytes(content.digest), .number(content.width), .number(content.height)]
      ) { matches.append(string($0, 0)) }
      for id in matches {
        let existing = try entry(id, in: db)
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

  private func insert(_ item: Entry, content: Content, into db: Database, evict: Bool) throws {
    let clip = item.clip
    try makeRoom(db, bytes: clip.data.count, evict: evict)
    var key = ""
    if clip.kind.isImage, let assets {
      key = UUID().uuidString
      staged.append(key)
      try assets.write(clip, key: key)
    }
    let text = clip.searchableText
    let summary = String(text.unicodeScalars.prefix(512))
    let format =
      clip.kind == .text
      ? HistoryFormat.classify(String(text.unicodeScalars.prefix(65536))) : .plain
    try db.execute(
      """
      INSERT INTO clips(id,kind,created,updated,star,width,height,digest,size,asset,preview,truncated,source,format,textLength)
      VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      """,
      [
        .string(item.id), .number(clip.kind.rawValue), .time(clip.created), .time(item.updated),
        .number(item.star ? 1 : 0), .number(content.width), .number(content.height),
        .bytes(content.digest),
        .number(clip.data.count), .string(key), .string(summary),
        .number(summary.utf8.count < text.utf8.count ? 1 : 0),
        .string(clip.source ?? ""), .number(format.rawValue), .number(text.utf16.count),
      ])
    if key.isEmpty {
      try db.execute(
        "INSERT INTO bodies SELECT seq,? FROM clips WHERE id=?",
        [.bytes(clip.data), .string(item.id)])
    }
    if !text.isEmpty {
      try db.execute(
        "INSERT INTO clip_search(rowid,body) SELECT seq,? FROM clips WHERE id=?",
        [.string(String(text.unicodeScalars.prefix(65536))), .string(item.id)])
    }
  }

  func indexCapture(_ id: String, text: String) throws {
    try transaction(on: open()) { db in
      let prefix = String(text.unicodeScalars.prefix(65536))
      let summary = String(prefix.unicodeScalars.prefix(512))
      try db.execute(
        "UPDATE clips SET preview=?,truncated=?,textLength=? WHERE id=? AND kind=?",
        [
          .string(summary), .number(summary.utf8.count < prefix.utf8.count ? 1 : 0),
          .number(prefix.utf16.count), .string(id), .number(Clip.Kind.capture.rawValue),
        ])
      guard db.affected == 1 else { return }
      try db.execute(
        "INSERT OR REPLACE INTO clip_search(rowid,body) SELECT seq,? FROM clips WHERE id=?",
        [.string(prefix), .string(id)])
    }
  }

  func indexedHits(_ query: String) throws -> [String: HistoryMatch] {
    guard query.unicodeScalars.count >= 3, query.utf8.count <= 512, !query.utf8.contains(0) else {
      return [:]
    }
    let phrase = "\"" + query.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    var hits: [String: HistoryMatch] = [:]
    try open().execute(
      """
      SELECT id,body FROM clip_search JOIN clips ON clips.seq=clip_search.rowid
      WHERE clip_search MATCH ? AND truncated=1
      """, [.string(phrase)]
    ) { s in
      try Task.checkCancellation()
      if let match = HistoryMatch.literal(query, in: string(s, 1)) { hits[string(s, 0)] = match }
    }
    return hits
  }

  func searchText(_ row: HistoryRow) throws -> String {
    if !row.kind.isImage { return try clip(row.id).searchableText }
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
    try transaction(on: open()) {
      try $0.execute(keepingStars ? "DELETE FROM clips WHERE star=0" : "DELETE FROM clips")
    }
  }
}
