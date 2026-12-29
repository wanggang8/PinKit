import Foundation

@main struct HistoryScaleProbe {
  static func median(_ times: [Double]) -> Double { times.sorted()[times.count / 2] }
  static func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
  @MainActor static func main() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    for big in [0, 1, 5] {
      let store = HistoryStore(url: root.appending(path: "sample-\(big).sqlite"))
      for i in 0..<100 {
        let message =
          "HEADKEY-\(i)"
          + String(repeating: "a", count: i >= 100 - big ? 20 * 1024 * 1024 - 32 : 1000)
          + "-TAILKEY-\(i)"
        try await store.record(.text(message))
        if i == 99 {
          let rows = try await store.list()
          let data = try await store.clip(rows[0].id).data
          precondition(rows.count == 100 && data == Data(message.utf8))
        }
      }
      var list = [Double]()
      var fast = [Double]()
      var tail = [Double]()
      var miss = [Double]()
      var head = [Double]()
      for _ in 0..<5 {
        var start = now()
        let rows = try await store.list()
        list.append(now() - start)
        let t = now()
        var first: Double?
        let a = try await store.search("HEADKEY-99", in: rows) { hits in
          if first == nil && hits[rows[0].id] != nil { first = now() - t }
        }
        head.append(now() - t)
        fast.append(first ?? (now() - t))
        start = now()
        let b = try await store.search("TAILKEY-99", in: rows)
        tail.append(now() - start)
        start = now()
        let c = try await store.search("XYZNOTFOUND", in: rows)
        miss.append(now() - start)
        precondition(
          a[rows[0].id]?.rank == .literal && b[rows[0].id]?.rank == .literal && c.isEmpty)
        let preview = try await store.preview(rows[0], offset: nil, matches: b[rows[0].id]!.ranges)
        precondition(
          preview.text.contains("TAILKEY-99") && preview.text.utf16.count <= HistoryPage.length)
      }
      print(
        "20 MiB rows", big, "median ms list, first head, final head, tail, miss",
        [list, fast, head, tail, miss].map(median))
    }

    let store = HistoryStore(url: root.appending(path: "scale.sqlite"), maxCount: 10000)
    for i in 1...10000 {
      try await store.record(.text("Project / 测试记录 \(i)"))
      if i == 1000 || i == 10000 {
        let start = now()
        let rows = try await store.list()
        let listed = now()
        let hits = try await store.search("测试记录 987", in: rows)
        precondition(rows.count == i && hits.values.contains { $0.rank == .literal })
        print(i, "rows, list ms", listed - start, "search ms", now() - listed)
      }
    }
  }
}
