import Foundation
import SQLite3

enum HistoryValue {
  case string(String)
  case number(Int)
  case time(Date)
  case bytes(Data)
}

final class HistoryDatabase {
  private let handle: OpaquePointer
  init(_ path: String, readOnly: Bool = false) throws {
    var db: OpaquePointer?
    let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
    let status = sqlite3_open_v2(path, &db, flags, nil)
    guard status == SQLITE_OK, let db else {
      sqlite3_close(db)
      throw HistoryError.database(status)
    }
    handle = db
    if path != ":memory:" {
      // Allow dirty pages to spill during a large incremental BLOB write.
      try execute("PRAGMA cache_size=-2048")
      try execute("PRAGMA cache_spill=ON")
    }
  }
  deinit { sqlite3_close(handle) }

  var inTransaction: Bool { sqlite3_get_autocommit(handle) == 0 }
  var affected: Int32 { sqlite3_changes(handle) }

  func readCancellable(_ sql: String, _ values: [HistoryValue], row: (OpaquePointer) throws -> Void)
    throws
  {
    try Task.checkCancellation()
    sqlite3_progress_handler(handle, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
    defer { sqlite3_progress_handler(handle, 0, nil, nil) }
    do { try execute(sql, values, row: row) } catch HistoryError.database(SQLITE_INTERRUPT)
      where Task.isCancelled
    {
      throw CancellationError()
    }
  }

  func withText<T>(_ id: String, _ read: (HistoryBlob) throws -> T) throws -> T {
    try Task.checkCancellation()
    var value: T?
    // Keep the row lookup open while reading, so an evicted rowid can't be reused underneath us.
    try execute(
      "SELECT seq FROM clips WHERE id=? AND kind=?",
      [.string(id), .number(Clip.Kind.text.rawValue)]
    ) { row in
      var raw: OpaquePointer?
      let result = sqlite3_blob_open(
        handle, "main", "bodies", "payload", sqlite3_column_int64(row, 0), 0, &raw)
      guard result == SQLITE_OK, let raw else { throw HistoryError.database(result) }
      defer { sqlite3_blob_close(raw) }
      value = try read(HistoryBlob(raw: raw))
    }
    guard let value else { throw HistoryError.missing }
    return value
  }

  func insertBody(_ data: Data, seq: Int) throws {
    guard data.count <= sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, -1) else {
      throw HistoryError.capacity
    }
    if data.count <= HistoryText.blockSize {
      try execute("INSERT INTO bodies VALUES (?,?)", [.number(seq), .bytes(data)])
      return
    }
    try execute("INSERT INTO bodies VALUES (?,zeroblob(?))", [.number(seq), .number(data.count)])
    var raw: OpaquePointer?
    let status = sqlite3_blob_open(handle, "main", "bodies", "payload", Int64(seq), 1, &raw)
    guard status == SQLITE_OK, let raw else { throw HistoryError.database(status) }
    defer { sqlite3_blob_close(raw) }
    try data.withUnsafeBytes { buffer in
      guard let bytes = buffer.baseAddress else { throw HistoryError.invalidText }
      for start in stride(from: 0, to: data.count, by: HistoryText.blockSize) {
        try Task.checkCancellation()
        let count = min(HistoryText.blockSize, data.count - start)
        let rc = sqlite3_blob_write(raw, bytes.advanced(by: start), Int32(count), Int32(start))
        guard rc == SQLITE_OK else { throw HistoryError.database(rc) }
      }
    }
  }

  var lastID: Int { Int(sqlite3_last_insert_rowid(handle)) }

  func matchBody(_ row: HistoryRow, initial: HistoryTextScanner) throws -> HistoryMatch? {
    try withText(row.id) { blob -> HistoryMatch? in
      var scanner = initial
      var byte = 0
      while byte < row.byteCount {
        let block = try blob.block(at: byte, limit: HistoryText.blockSize)
        let hit = autoreleasepool { scanner.scan(block) }
        try Task.checkCancellation()
        byte += block.utf8.count
        if let hit {
          if byte < row.byteCount && hit.excerpt.utf16.count < 100 {
            let tail = try blob.block(at: byte, limit: 512)
            return HistoryMatch(
              rank: hit.rank, ranges: hit.ranges,
              excerpt: HistoryMatch.snippet((hit.excerpt + tail) as NSString, from: 0))
          }
          return hit
        }
      }
      return scanner.fuzzyMatch ?? HistoryMatch.metadata(initial.query, row: row)
    }
  }

  func execute(
    _ sql: String, _ values: [HistoryValue] = [], row: (OpaquePointer) throws -> Void = { _ in }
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
        guard bytes.count <= sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, -1) else {
          throw HistoryError.capacity
        }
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

// A search may hold a read snapshot for an entire note. Keep writes and previews available.
actor HistoryReader {
  let url: URL
  private var connection: HistoryDatabase?
  init(_ url: URL) { self.url = url }

  func match(_ row: HistoryRow, initial: HistoryTextScanner) throws -> HistoryMatch? {
    try Task.checkCancellation()
    let db = try connection ?? HistoryDatabase(url.path, readOnly: true)
    connection = db
    return try db.matchBody(row, initial: initial)
  }
}

struct HistoryBlob {
  func equals(_ data: Data) throws -> Bool {
    guard data.count == Int(sqlite3_blob_bytes(raw)) else { return false }
    return try data.withUnsafeBytes { buffer in
      guard let bytes = buffer.baseAddress else { return false }
      var part = [UInt8](repeating: 0, count: min(data.count, HistoryText.blockSize))
      for start in stride(from: 0, to: data.count, by: HistoryText.blockSize) {
        try Task.checkCancellation()
        let n = min(data.count - start, part.count)
        let status = sqlite3_blob_read(raw, &part, Int32(n), Int32(start))
        guard status == SQLITE_OK else { throw HistoryError.database(status) }
        if memcmp(bytes.advanced(by: start), part, n) != 0 { return false }
      }
      return true
    }
  }

  func page(
    _ row: HistoryRow, from initial: (units: Int, bytes: Int), start: Int, end: Int,
    matches: [NSRange]
  ) throws -> HistoryPage {
    var position = initial
    var window = ""
    while position.bytes < row.byteCount {
      let remaining = end - position.units - window.utf16.count
      let budget =
        row.byteCount == row.textLength
        ? remaining + 2 : min(HistoryText.blockSize, remaining * 3 + 8)
      let block = try block(at: position.bytes, limit: budget)
      try Task.checkCancellation()
      position.bytes += block.utf8.count
      let length = block.utf16.count
      if window.isEmpty && position.units + length <= start {
        position.units += length
        continue
      }
      window += block
      if length >= remaining { break }
    }
    return HistoryPage(
      window, offset: start, end: end, matches: matches, base: position.units,
      fullLength: row.textLength)
  }

  let raw: OpaquePointer
  func block(at start: Int, limit: Int) throws -> String {
    try Task.checkCancellation()
    let total = Int(sqlite3_blob_bytes(raw))
    guard start >= 0, start < total else { throw HistoryError.missing }
    var count = min(total - start, limit + 1)
    while true {
      try Task.checkCancellation()
      var data = Data(count: count)
      let status = data.withUnsafeMutableBytes {
        sqlite3_blob_read(raw, $0.baseAddress, Int32(count), Int32(start))
      }
      guard status == SQLITE_OK else { throw HistoryError.database(status) }
      if let text = try HistoryText.decode(data, final: start + count == total) { return text }
      count = min(total - start, count * 2)
    }
  }
}

extension HistoryDatabase {
  func registerImage(seq: Int, bytes: Int) throws {
    try execute("INSERT OR REPLACE INTO image_sizes VALUES (?,?)", [.number(seq), .number(bytes)])
  }

  func index(_ info: HistoryTextInfo, seq: Int) throws {
    for point in info.offsets {
      try Task.checkCancellation()
      try execute(
        "INSERT INTO body_offsets VALUES (?,?,?)",
        [.number(seq), .number(point.units), .number(point.bytes)])
    }
    if !info.prefix.isEmpty {
      try execute(
        "INSERT INTO clip_search(rowid,body) VALUES (?,?)", [.number(seq), .string(info.prefix)])
      let terms = try HanQuery.tokens(info.prefix)
      if !terms.isEmpty {
        try execute(
          "INSERT INTO short_search(rowid,terms) VALUES (?,?)", [.number(seq), .string(terms)])
      }
    }
  }

  func updateIndex(_ info: HistoryTextInfo, seq: Int) throws {
    try execute(
      "UPDATE clips SET preview=?,truncated=?,textLength=? WHERE seq=?",
      [
        .string(info.summary), .number(info.summary.utf16.count < info.length ? 1 : 0),
        .number(info.length), .number(seq),
      ])
    try execute("DELETE FROM body_offsets WHERE seq=?", [.number(seq)])
    try execute("DELETE FROM clip_search WHERE rowid=?", [.number(seq)])
    try execute("DELETE FROM short_search WHERE rowid=?", [.number(seq)])
    try index(info, seq: seq)
  }

  func reindex(assets: HistoryAssets?) throws {
    var items = [(Int, String, Clip.Kind, Int, String)]()
    try execute(
      """
      SELECT seq,id,kind,CASE WHEN kind IN (0,3) AND NOT EXISTS(
        SELECT 1 FROM bodies b WHERE b.seq=clips.seq AND length(b.payload)=clips.size
      ) THEN 0 ELSE size END,asset FROM clips
      """
    ) { s in
      guard let kind = Clip.Kind(rawValue: Int(sqlite3_column_int(s, 2))) else {
        throw HistoryError.version
      }
      items.append(
        (
          Int(sqlite3_column_int64(s, 0)), String(cString: sqlite3_column_text(s, 1)), kind,
          Int(sqlite3_column_int64(s, 3)), String(cString: sqlite3_column_text(s, 4))
        ))
    }
    for (seq, id, kind, size, key) in items {
      try Task.checkCancellation()
      if kind.isImage, let assets {
        try registerImage(seq: seq, bytes: assets.upgrade(key, bytes: size))
      }
      let info: HistoryTextInfo
      if !kind.isImage && size == 0 {
        info = HistoryTextInfo("")
      } else if kind == .text {
        do {
          info = try withText(id) { blob in
            try HistoryTextInfo(byteCount: size) {
              try blob.block(at: $0, limit: HistoryText.blockSize)
            }
          }
        } catch HistoryError.invalidText {
          info = HistoryTextInfo("")
        }
      } else {
        var text = ""
        try execute("SELECT body FROM clip_search WHERE rowid=?", [.number(seq)]) { s in
          let bytes = UnsafeBufferPointer(
            start: sqlite3_column_text(s, 0), count: Int(sqlite3_column_bytes(s, 0)))
          text = String(decoding: bytes, as: UTF8.self)
        }
        if kind == .files {
          try execute("SELECT payload FROM bodies WHERE seq=?", [.number(seq)]) { s in
            guard let p = sqlite3_column_blob(s, 0) else { throw HistoryError.missing }
            text =
              Clip(kind: .files, data: Data(bytes: p, count: Int(sqlite3_column_bytes(s, 0))))
              .searchableText
          }
        }
        info = HistoryTextInfo(text)
      }
      try updateIndex(info, seq: seq)
    }
  }
}
