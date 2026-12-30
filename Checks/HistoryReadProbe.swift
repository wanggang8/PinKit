import Foundation

@main
struct HistoryReadProbe {
  enum Failure: Error { case mismatch }

  static func peak() throws -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { throw Failure.mismatch }
    return Int(info.ledger_phys_footprint_peak)
  }

  static func main() async throws {
    let arguments = CommandLine.arguments
    if arguments.count == 1 {
      let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      for kind in ["ascii", "mixed"] {
        let file = root.appending(path: kind + ".sqlite")
        let unit = kind == "ascii" ? "abcdefgh" : "中文🙂abc"
        let body =
          String(repeating: unit, count: (20 * 1024 * 1024) / unit.utf8.count) + "END_OF_NOTE"
        let store = HistoryStore(url: file)
        try await store.record(.text(body))
        for command in ["preview", "search", "cancel"] {
          let child = Process()
          child.executableURL = URL(fileURLWithPath: arguments[0])
          child.arguments = [file.path, command, kind]
          try child.run()
          child.waitUntilExit()
          guard child.terminationStatus == 0 else { throw Failure.mismatch }
        }
      }
      return
    }

    let store = HistoryStore(url: URL(fileURLWithPath: arguments[1]))
    let rows = try await store.list()
    guard rows.count == 1, let row = rows.first else { throw Failure.mismatch }
    let before = try peak()
    var times = [Double]()
    var cancelled = 0
    for _ in 0..<5 {
      var start = ProcessInfo.processInfo.systemUptime
      switch arguments[2] {
      case "preview":
        let page = try await store.preview(row, offset: row.textLength - 4096, matches: [])
        guard page.text.hasSuffix("END_OF_NOTE"), page.text.utf16.count <= 4097 else {
          throw Failure.mismatch
        }
      case "search":
        let hits = try await store.search("end_of_note", in: rows)
        guard hits[row.id]?.ranges.first == NSRange(location: row.textLength - 11, length: 11)
        else { throw Failure.mismatch }
      case "cancel":
        let task = Task.detached { try await store.search("absent012345", in: rows) }
        try await Task.sleep(for: .milliseconds(2))
        start = ProcessInfo.processInfo.systemUptime
        task.cancel()
        do { _ = try await task.value } catch is CancellationError { cancelled += 1 }
      default: throw Failure.mismatch
      }
      times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
    }
    let delta = Double(try peak() - before) / 1_048_576
    print(
      arguments[3], arguments[2], "median ms", times.sorted()[2], "peak delta MiB", delta,
      "cancelled", cancelled)
  }
}
