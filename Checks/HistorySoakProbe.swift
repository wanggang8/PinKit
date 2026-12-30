import CoreGraphics
import Foundation
import SQLite3

@main struct HistorySoakProbe {
  enum Failure: Error { case mismatch, overBudget }

  static func image(_ number: Int) throws -> Clip {
    guard let ctx = Renderer.bitmap(width: 3840, height: 2160) else { throw Failure.mismatch }
    ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.48, blue: 0.87, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 3840, height: 2160))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 32 + number % 3700, height: 260))
    guard let img = ctx.makeImage() else { throw Failure.mismatch }
    return Clip(kind: .capture, data: try Renderer.encodePNG(img))
  }

  static func memory() throws -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
    let status = withUnsafeMutablePointer(to: &info) { p in
      p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    guard status == KERN_SUCCESS else { throw Failure.mismatch }
    return Int(info.phys_footprint / 1_048_576)
  }

  static func diskBytes(_ folder: URL) throws -> Int {
    var bytes = 0
    for file in try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey])
    {
      let values = try file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
      if values.isDirectory == true {
        bytes += try diskBytes(file)
      } else if let size = values.fileSize {
        bytes += size
      } else {
        throw Failure.mismatch
      }
    }
    return bytes
  }

  static func main() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "soak.sqlite")
    let budget = 128 * 1024 * 1024
    let store = HistoryStore(url: url, maxCount: 10000, maxBytes: budget)
    let seconds = Int(ProcessInfo.processInfo.environment["PINKIT_SOAK_SECONDS"] ?? "") ?? 600
    let interval = Int(ProcessInfo.processInfo.environment["PINKIT_SOAK_INTERVAL_MS"] ?? "") ?? 20
    guard seconds > 0, interval > 0 else { throw Failure.mismatch }
    let favorite = "favorite-🧭-keep"
    try await store.record(.text(favorite))
    let row = try await store.list()[0]
    try await store.star(row)
    var expected = Set<String>()
    for i in 1..<10000 {
      if i % 100 == 0 {
        let shot = try autoreleasepool { try image(i / 100) }
        guard let id = try await store.record(shot) else { throw Failure.mismatch }
        let thumb = try await store.thumbnail(id, size: 100)
        guard thumb.width == 100, try await store.clip(id).data == shot.data else {
          throw Failure.mismatch
        }
      } else {
        let text = "合成条目 \(i) " + (i % 47 == 0 ? "项目验收" : "normal text")
        guard let id = try await store.record(.text(text)) else { throw Failure.mismatch }
        if i % 47 == 0 { expected.insert(id) }
      }
    }
    let begin = ContinuousClock.now
    let initial = try await store.snapshot()
    guard initial.keys.count == 10000, initial.rows.count == 100, initial.keys.last?.id == row.id
    else { throw Failure.mismatch }
    print(
      "initial keys", initial.keys.count, "rows", initial.rows.count, "latency",
      begin.duration(to: .now))
    let start = ContinuousClock.now
    let limit = start + .seconds(seconds)
    var writes = 0
    var searches = 0
    var shots = 99
    var report = start
    var latency = [Double]()
    while ContinuousClock.now < limit {
      let text = "sequence-\(writes) " + (writes % 31 == 0 ? "项目验收" : "日常记录🙂")
      guard let id = try await store.record(.text(text)) else { throw Failure.mismatch }
      if writes % 31 == 0 { expected.insert(id) }
      writes += 1
      if writes % 25 == 0 {
        guard try await store.clip(id).text == text else { throw Failure.mismatch }
      }
      if writes % 120 == 0 {
        let snapshot = try await store.snapshot()
        guard snapshot.keys.count == 10000, snapshot.rows.count == 100, snapshot.rows[0].id == id
        else { throw Failure.mismatch }
        expected.formIntersection(snapshot.keys.map(\.id))
        let now = ProcessInfo.processInfo.systemUptime
        async let search = store.pagedSearch("验收", in: snapshot.keys) { _, _ in }
        let nextIDs = snapshot.keys[100..<200].map(\.id)
        let next = try await store.page(nextIDs)
        guard next.map(\.id) == nextIDs else { throw Failure.mismatch }
        let hits = try await search
        latency.append((ProcessInfo.processInfo.systemUptime - now) * 1000)
        guard !hits.isEmpty, Set(hits.keys) == expected,
          hits.values.allSatisfy({ $0.rank == .literal && $0.excerpt.contains("验收") })
        else { throw Failure.mismatch }
        searches += 1
      }
      if writes % 300 == 0 {
        shots += 1
        let shot = try autoreleasepool { try image(shots) }
        guard let key = try await store.record(shot),
          try await store.thumbnail(key, size: 620).width == 620
        else { throw Failure.mismatch }
      }
      if ContinuousClock.now >= report {
        let usage = try await store.usage()
        print(
          "elapsed", start.duration(to: .now), "writes", writes, "queries", searches, "images",
          shots, "MiB", try memory(), "disk", usage.total)
        FileHandle.standardOutput.synchronizeFile()
        report = .now + .seconds(30)
        guard try diskBytes(folder) == usage.total else { throw Failure.mismatch }
        guard usage.total <= budget else { throw Failure.overBudget }
      }
      try await Task.sleep(for: .milliseconds(interval))
    }
    let reopened = HistoryStore(url: url, maxCount: 10000, maxBytes: budget)
    let last = try await reopened.snapshot()
    guard last.keys.count == 10000, try await reopened.clip(row.id).text == favorite,
      last.keys.last?.star == true
    else { throw Failure.mismatch }
    let db = try HistoryDatabase(url.path)
    var integrity = ""
    try db.execute("PRAGMA integrity_check") {
      integrity = String(cString: sqlite3_column_text($0, 0))
    }
    try db.execute("PRAGMA foreign_key_check") { _ in throw Failure.mismatch }
    try db.execute("INSERT INTO clip_search(clip_search) VALUES('integrity-check')")
    try db.execute("INSERT INTO short_search(short_search) VALUES('integrity-check')")
    guard integrity == "ok", try await reopened.usage().total == diskBytes(folder) else {
      throw Failure.mismatch
    }
    latency.sort()
    print(
      "verified", writes, "writes", shots, "4K captures", searches, "searches, median ms",
      latency.isEmpty ? 0 : latency[latency.count / 2], "disk", try await reopened.usage().total,
      "MiB", try memory())
  }
}
