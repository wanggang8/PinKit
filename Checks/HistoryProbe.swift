import AppKit

@main @MainActor
struct HistoryProbe {
  enum Failure: Error { case setup, mismatch }
  static func main() async throws {
    _ = NSApplication.shared
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    try await exercise(path)
  }

  static func exercise(_ path: URL) async throws {
    let size = CGRect(x: 0, y: 0, width: 3840, height: 2160)
    guard let context = Renderer.bitmap(width: 3840, height: 2160),
      let region = Selection(size)
    else { throw Failure.setup }
    for y in stride(from: 0, to: 2160, by: 40) {
      for x in stride(from: 0, to: 3840, by: 40) {
        context.setFillColor(
          CGColor(
            srgbRed: CGFloat(x % 256) / 255, green: CGFloat(y % 256) / 255, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: x, y: y, width: 40, height: 40))
      }
    }
    let board = NSPasteboard.withUniqueName()
    let key = UUID().uuidString
    guard let defaults = UserDefaults(suiteName: key) else { throw Failure.setup }
    let store = HistoryStore(url: path.appendingPathComponent("items.sqlite"))
    let clipboard = Clipboard(board)
    let history = HistoryService(defaults: defaults, clipboard: clipboard, store: store)
    defer {
      history.stop()
      board.releaseGlobally()
      defaults.removePersistentDomain(forName: key)
    }
    history.policy.captures = true
    var times = [String: [Double]]()
    func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    for i in 0..<8 {
      context.setFillColor(CGColor(srgbRed: CGFloat(i + 1) / 10, green: 0, blue: 0, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
      guard let image = context.makeImage() else { throw Failure.setup }
      let start = now()
      let data = try await Task.detached { try Renderer.png(image, selection: region) }.value
      let clip = Clip(kind: .capture, data: data)
      try clipboard.copy(clip)
      let delivered = now()
      await history.flush()
      let recorded = now()
      let list = try await store.list()
      guard list.count == i + 1, let row = list.first, try await store.clip(row.id).data == data,
        board.data(forType: .png) == data, history.issue == nil
      else { throw Failure.mismatch }
      try await store.star(row)
      times["pngCopy", default: []].append(delivered - start)
      times["newHistory", default: []].append(recorded - delivered)
      var updated = row.updated
      for _ in 0..<3 {
        let count = board.changeCount
        let repeatStart = now()
        let value = try await store.clip(row.id)
        try clipboard.copy(value)
        await history.flush()
        let refreshed = try await store.list()
        let end = now()
        guard refreshed.count == i + 1, let latest = refreshed.first, latest.id == row.id,
          latest.star, latest.updated > updated, board.changeCount != count,
          board.data(forType: .png) == data,
          history.issue == nil
        else { throw Failure.mismatch }
        updated = latest.updated
        times["recopyAndReload", default: []].append(end - repeatStart)
      }
    }
    print(String(decoding: try JSONEncoder().encode(times), as: UTF8.self))
  }
}
