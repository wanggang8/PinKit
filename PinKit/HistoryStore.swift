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
    case .text: preview
    }
  }
  let updated: Date
  let width: Int
  let height: Int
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
      case .string(let s): rc = sqlite3_bind_text(statement, i, s, -1, transient)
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
    if clip.kind == .text {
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
  private let maxCount: Int
  private let maxBytes: Int
  private var connection: Database?
  private var recentImage: (id: String, byteCount: Int)?
  init(url: URL?, maxCount: Int = 100, maxBytes: Int = 200 * 1024 * 1024) {
    self.url = url
    self.maxCount = maxCount
    self.maxBytes = maxBytes
  }

  private func open() throws -> Database {
    if let connection { return connection }
    if let url {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    let db = try Database(url?.path ?? ":memory:")
    var version = 0
    try db.execute("PRAGMA user_version") { version = Int(sqlite3_column_int($0, 0)) }
    guard version <= 1 else { throw HistoryError.version }
    if version == 0 {
      try transaction(on: db) { db in
        try db.execute(
          """
          CREATE TABLE clips(
            id TEXT PRIMARY KEY, kind INTEGER NOT NULL, created REAL NOT NULL, updated REAL NOT NULL,
            star INTEGER NOT NULL, width INTEGER NOT NULL, height INTEGER NOT NULL,
            digest BLOB NOT NULL, payload BLOB NOT NULL)
          """)
        try db.execute("CREATE INDEX by_content ON clips(digest)")
        try db.execute("PRAGMA user_version=1")
      }
    }
    connection = db
    return db
  }

  private func transaction<T>(on db: Database, _ work: (Database) throws -> T) throws -> T {
    try db.execute("BEGIN IMMEDIATE")
    do {
      let result = try work(db)
      try db.execute("COMMIT")
      return result
    } catch {
      try db.execute("ROLLBACK")
      throw error
    }
  }

  func list() throws -> [HistoryRow] {
    var rows: [HistoryRow] = []
    try open().execute(
      """
      SELECT id, kind, created, updated, star, width, height,
       CASE WHEN kind=0 THEN substr(CAST(payload AS TEXT),1,4096) END, length(payload)
      FROM clips ORDER BY updated DESC,rowid DESC LIMIT ?
      """, [.number(maxCount)]
    ) { s in
      guard let kind = Clip.Kind(rawValue: Int(sqlite3_column_int(s, 1))) else {
        throw HistoryError.version
      }
      let created = Date(timeIntervalSince1970: sqlite3_column_double(s, 2))
      let preview = kind == .text ? String(cString: sqlite3_column_text(s, 7)) : ""
      rows.append(
        HistoryRow(
          id: String(cString: sqlite3_column_text(s, 0)), kind: kind, preview: preview,
          truncated: kind == .text && sqlite3_column_int(s, 8) > preview.utf8.count,
          created: created,
          updated: Date(timeIntervalSince1970: sqlite3_column_double(s, 3)),
          width: Int(sqlite3_column_int(s, 5)), height: Int(sqlite3_column_int(s, 6)),
          star: sqlite3_column_int(s, 4) != 0))
    }
    return rows
  }

  func clip(_ id: String) throws -> Clip {
    let clip = try entry(id, in: open()).clip
    if clip.kind != .text { recentImage = (id, clip.data.count) }
    return clip
  }

  private func entry(_ id: String, in db: Database) throws -> Entry {
    var result: Entry?
    try db.execute(
      "SELECT kind,created,payload,updated,star FROM clips WHERE id=?", [.string(id)]
    ) { s in
      guard let kind = Clip.Kind(rawValue: Int(sqlite3_column_int(s, 0))),
        let bytes = sqlite3_column_blob(s, 2)
      else { throw HistoryError.version }
      let clip = Clip(
        kind: kind, data: Data(bytes: bytes, count: Int(sqlite3_column_bytes(s, 2))),
        created: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)))
      result = Entry(
        id: id, clip: clip, updated: Date(timeIntervalSince1970: sqlite3_column_double(s, 3)),
        star: sqlite3_column_int(s, 4) != 0)
    }
    guard let result else { throw HistoryError.missing }
    return result
  }

  func thumbnail(_ id: String, size: Int) throws -> CGImage {
    try Task.checkCancellation()
    return try entry(id, in: open()).clip.image(maxSize: size)
  }

  private func makeRoom(_ db: Database, bytes: Int, evict: Bool) throws {
    var count = 0
    var total = 0
    try db.execute("SELECT count(*),coalesce(sum(length(payload)),0) FROM clips") { s in
      count = Int(sqlite3_column_int(s, 0))
      total = Int(sqlite3_column_int64(s, 1))
    }
    while count >= maxCount || total + bytes > maxBytes {
      var victim: String?
      var length = 0
      if evict {
        try db.execute(
          "SELECT id,length(payload) FROM clips WHERE star=0 ORDER BY updated,rowid LIMIT 1"
        ) { s in
          victim = String(cString: sqlite3_column_text(s, 0))
          length = Int(sqlite3_column_int(s, 1))
        }
      }
      guard let victim else { throw HistoryError.capacity }
      try db.execute("DELETE FROM clips WHERE id=?", [.string(victim)])
      count -= 1
      total -= length
    }
  }

  private func refreshRecentImage(_ value: Clip) throws -> Bool {
    guard value.kind != .text, let recentImage, recentImage.byteCount == value.data.count,
      let db = connection
    else { return false }
    return try transaction(on: db) { db in
      try db.execute(
        "UPDATE clips SET updated=? WHERE id=? AND kind=? AND payload=?",
        [.time(Date()), .string(recentImage.id), .number(value.kind.rawValue), .bytes(value.data)])
      try Task.checkCancellation()
      return db.affected != 0
    }
  }

  func record(_ value: Clip, allowCaptures: Bool = true) throws {
    guard value.canRecord, !value.data.isEmpty, allowCaptures || value.kind != .capture else {
      return
    }
    guard value.data.count <= maxBytes else { throw HistoryError.capacity }
    try Task.checkCancellation()
    if try refreshRecentImage(value) { return }
    let content = try Content(value)
    try Task.checkCancellation()
    let recorded = try transaction(on: open()) { db -> String? in
      var matches: [String] = []
      try db.execute(
        "SELECT id FROM clips WHERE digest=? AND width=? AND height=?",
        [.bytes(content.digest), .number(content.width), .number(content.height)]
      ) {
        matches.append(String(cString: sqlite3_column_text($0, 0)))
      }
      for id in matches {
        let existing = try entry(id, in: db)
        let old = existing.clip
        if try old.data != value.data && Content(old).pixels != content.pixels { continue }
        guard old.kind != .capture || allowCaptures else { return nil }
        if value.kind == .capture && (old.kind != .capture || old.data != value.data) {
          // Replace the imported file too. Pixel equality says nothing about PNG metadata.
          try db.execute("DELETE FROM clips WHERE id=?", [.string(id)])
          var replacement = value
          if old.kind == .capture { replacement.created = old.created }
          try insert(
            Entry(id: id, clip: replacement, updated: Date(), star: existing.star),
            content: content, into: db, evict: true)
        } else {
          try db.execute("UPDATE clips SET updated=? WHERE id=?", [.time(Date()), .string(id)])
        }
        try Task.checkCancellation()
        return id
      }
      let id = UUID().uuidString
      try insert(
        Entry(id: id, clip: value, updated: Date(), star: false), content: content,
        into: db, evict: true)
      try Task.checkCancellation()
      return id
    }
    if let recorded, value.kind != .text { recentImage = (recorded, value.data.count) }
  }

  private func insert(_ item: Entry, content: Content, into db: Database, evict: Bool) throws {
    try makeRoom(db, bytes: item.clip.data.count, evict: evict)
    try db.execute(
      "INSERT INTO clips VALUES(?,?,?,?,?,?,?,?,?)",
      [
        .string(item.id), .number(item.clip.kind.rawValue), .time(item.clip.created),
        .time(item.updated),
        .number(item.star ? 1 : 0), .number(content.width), .number(content.height),
        .bytes(content.digest), .bytes(item.clip.data),
      ])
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
    try open().execute(keepingStars ? "DELETE FROM clips WHERE star=0" : "DELETE FROM clips")
  }
}
