import Foundation
import SQLite3

struct HistoryUsage: Sendable {
  let database: Int
  let media: Int
  let journal: Int
  var total: Int { database + media + journal }
}

extension HistoryDatabase {
  func scalar(_ sql: String) throws -> Int {
    var value = 0
    try execute(sql) { value = Int(sqlite3_column_int64($0, 0)) }
    return value
  }

  var usedBytes: Int {
    get throws {
      let pages = try scalar("PRAGMA page_count") - scalar("PRAGMA freelist_count")
      return try pages * scalar("PRAGMA page_size")
    }
  }

  func compactIndexes() throws {
    try execute("INSERT INTO clip_search(clip_search) VALUES('optimize')")
    try execute("INSERT INTO short_search(short_search) VALUES('optimize')")
  }

  func retire(_ count: Int, keeping seq: Int = -1) throws {
    guard count > 0 else { return }
    try execute(
      """
      DELETE FROM clips WHERE seq IN
        (SELECT seq FROM clips WHERE star=0 AND seq!=? ORDER BY updated,seq LIMIT ?)
      """, [.number(seq), .number(count)])
    guard affected == count else { throw HistoryError.capacity }
  }
}

extension HistoryStore {
  // Reserve room for WAL frames and the shared-memory directory. Checkpoint when they grow.
  var journalReserve: Int { min(4 * 1024 * 1024, maxBytes / 16) }

  func usage() throws -> HistoryUsage {
    let db = try open()
    guard let url else {
      return HistoryUsage(
        database: try db.scalar("SELECT coalesce(sum(size),0) FROM clips"), media: 0, journal: 0)
    }
    return try HistoryUsage(
      database: fileBytes(url), media: db.scalar("SELECT coalesce(sum(bytes),0) FROM image_sizes"),
      journal: journalBytes(url))
  }

  private func fileBytes(_ file: URL) throws -> Int {
    // URL resource values may cache the size from an earlier checkpoint.
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
      guard let bytes = attributes[.size] as? NSNumber else { throw HistoryError.missing }
      return bytes.intValue
    } catch CocoaError.fileReadNoSuchFile { return 0 }
  }

  private func journalBytes(_ url: URL) throws -> Int {
    try fileBytes(URL(fileURLWithPath: url.path + "-wal"))
      + fileBytes(URL(fileURLWithPath: url.path + "-shm"))
  }

  func reduceJournal(_ db: HistoryDatabase, force: Bool = false) throws {
    guard let url, try force || journalBytes(url) > journalReserve else { return }
    // An active reader keeps its snapshot. Its completion is another checkpoint opportunity.
    try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
  }

  func enforceBudget(_ db: HistoryDatabase, keeping seq: Int = -1, evict: Bool) throws {
    guard url != nil else { return }
    let allowance = maxBytes - journalReserve
    var compacted = false
    while true {
      try Task.checkCancellation()
      let used = try db.usedBytes + db.scalar("SELECT coalesce(sum(bytes),0) FROM image_sizes")
      if used <= allowance { return }
      if !compacted {
        try db.compactIndexes()
        compacted = true
        continue
      }
      guard evict else { throw HistoryError.capacity }
      // Batch only entries known to exceed the budget before accounting for the indexes.
      // A single short note can release many index pages.
      var excess =
        try db.scalar(
          """
          SELECT coalesce(sum(coalesce(i.bytes,c.size)),0)
          FROM clips c LEFT JOIN image_sizes i ON i.seq=c.seq
          """) - allowance
      var victims = 0
      if excess > 0 {
        try db.execute(
          """
          SELECT coalesce(i.bytes,c.size) FROM clips c LEFT JOIN image_sizes i ON i.seq=c.seq
          WHERE c.star=0 AND c.seq!=? ORDER BY c.updated,c.seq LIMIT 256
          """, [.number(seq)]
        ) { s in
          if excess > 0 {
            victims += 1
            excess -= Int(sqlite3_column_int64(s, 0))
          }
        }
      }
      try db.retire(max(1, victims), keeping: seq)
      compacted = false
    }
  }
}
