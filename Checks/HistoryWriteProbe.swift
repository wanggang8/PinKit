import AppKit

@main
struct HistoryWriteProbe {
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
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HistoryStore(url: root.appending(path: "write.sqlite"))
    if CommandLine.arguments.dropFirst().first == "--burst" {
      try await burst(store)
      return
    }
    let unit = "混合🙂abc"
    let note = Clip.text(String(repeating: unit, count: 20 * 1024 * 1024 / unit.utf8.count) + "END")
    let before = try peak()
    let start = ProcessInfo.processInfo.systemUptime
    let id = try await store.record(note)
    let inserted = ProcessInfo.processInfo.systemUptime
    let again = try await store.record(note)
    let end = ProcessInfo.processInfo.systemUptime
    print(
      "MiB peak delta", Double(try peak() - before) / 1_048_576, "write ms",
      (inserted - start) * 1000, "repeat ms", (end - inserted) * 1000)
    guard let id, id == again, try await store.clip(id).data == note.data else {
      throw Failure.mismatch
    }
  }

  @MainActor private static func burst(_ store: HistoryStore) async throws {
    let name = UUID().uuidString
    guard let defaults = UserDefaults(suiteName: name) else { throw Failure.mismatch }
    let board = NSPasteboard.withUniqueName()
    let service = HistoryService(defaults: defaults, clipboard: Clipboard(board), store: store)
    defer {
      service.stop()
      board.releaseGlobally()
      defaults.removePersistentDomain(forName: name)
    }
    service.policy.copies = true
    var failures = [String]()
    service.onFailure = { failures.append($0) }
    let start = ContinuousClock.now
    let size = 20 * 1024 * 1024
    let count = 10
    func sample(_ index: Int) -> Data {
      var bytes = Data(repeating: 97, count: size)
      bytes[0] = UInt8(65 + index)
      return bytes
    }
    for i in 0..<count {
      service.record(Clip(kind: .text, data: sample(i)))
      try await Task.sleep(until: start + .milliseconds(65 * (i + 1)), clock: .continuous)
    }
    let waiting = ContinuousClock.now
    await service.flush()
    let drain = waiting.duration(to: .now)
    let maxMiB = Double(try peak()) / 1_048_576
    let rows = try await store.list()
    guard failures.isEmpty, rows.count == count, !service.hasPendingWrites else {
      throw Failure.mismatch
    }
    for (i, row) in rows.reversed().enumerated() {
      guard try await store.clip(row.id).data == sample(i) else { throw Failure.mismatch }
    }
    print("verified", rows.count, "peak MiB", maxMiB, "drain", drain)
  }
}
