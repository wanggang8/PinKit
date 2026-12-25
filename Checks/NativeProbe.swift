import AppKit

@main @MainActor
struct NativeProbe {
  enum Failure: Error { case mismatch, writer, board }

  static func main() async {
    do { try await run() } catch {
      print("Probe failed", error)
      exit(1)
    }
  }

  static func run() async throws {
    if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "write",
      let interval = Int(CommandLine.arguments[3])
    {
      let name = NSPasteboard.Name(CommandLine.arguments[2])
      guard name != .general else { throw Failure.board }
      let writer = Clipboard(NSPasteboard(name: name))
      for i in 1...10 {
        try writer.copy(.text("test-\(i)"))
        try await Task.sleep(for: .milliseconds(interval))
      }
      return
    }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = Clipboard(board)
    print("Start", Date(), "pid", ProcessInfo.processInfo.processIdentifier)
    try measurePNG(clipboard)
    for interval in [1500, 650] {
      try await checkObserver(clipboard, interval: interval)
    }
    for _ in 1...5 {
      try await checkObserver(clipboard, interval: 100)
      try await checkObserver(clipboard, interval: 100, rapid: true)
    }
    try await search(clipboard)
    print("Complete", Date())
  }

  private static func measurePNG(_ clipboard: Clipboard) throws {
    let width = 3840
    let height = 2160
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    guard let context = Renderer.bitmap(width: width, height: height),
      let selection = Selection(bounds)
    else { throw CaptureError.render }
    for y in stride(from: 0, to: height, by: 40) {
      for x in stride(from: 0, to: width, by: 40) {
        context.setFillColor(
          CGColor(
            srgbRed: CGFloat(x % 256) / 255, green: CGFloat(y % 256) / 255, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: x, y: y, width: 40, height: 40))
      }
    }
    guard let image = context.makeImage() else { throw CaptureError.render }
    let expected = try Renderer.png(image, selection: selection)
    try clipboard.copy(Clip(kind: .capture, data: expected))
    guard let verification = Renderer.bitmap(width: width, height: height),
      let original = context.data, let output = verification.data,
      context.bytesPerRow == verification.bytesPerRow
    else { throw CaptureError.render }
    var times: [Double] = []
    for i in 1...30 {
      try autoreleasepool {
        let previous = clipboard.board.changeCount
        let start = DispatchTime.now().uptimeNanoseconds
        let png = try Renderer.png(image, selection: selection)
        try clipboard.copy(Clip(kind: .capture, data: png))
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        guard clipboard.board.changeCount != previous,
          case .ready(let read) = try clipboard.snapshot(manualPin: true), read.data == png,
          png == expected
        else { throw Failure.board }
        let decoded = try read.image()
        guard decoded.width == width, decoded.height == height else { throw Failure.mismatch }
        verification.draw(decoded, in: bounds)
        guard memcmp(original, output, height * context.bytesPerRow) == 0 else {
          throw Failure.mismatch
        }
        print("PNG 3840x2160", i, png.count, "bytes", ms, "ms")
        times.append(ms)
      }
    }
    times.sort()
    print("PNG 30/30 p50", times[14], "ms p95", times[28], "ms")
  }

  private static func checkObserver(_ clipboard: Clipboard, interval: Int, rapid: Bool = false)
    async throws
  {
    let suite = UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suite) else { throw Failure.board }
    let history = HistoryService(
      defaults: defaults, clipboard: clipboard, store: HistoryStore(url: nil))
    defer {
      history.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    history.policy = HistoryPolicy(copies: true, external: true, rapid: rapid)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = ["write", clipboard.board.name.rawValue, String(interval)]
    try process.run()
    while process.isRunning { try await Task.sleep(for: .milliseconds(200)) }
    guard process.terminationStatus == 0 else { throw Failure.writer }
    try await Task.sleep(for: .milliseconds(1300))
    await history.flush()
    let values = try await history.store.list()
    let ids = values.reversed().compactMap { Int($0.title.dropFirst(5)) }
    print(
      "Rapid", rapid, "interval", interval, "ms. Captured", ids, "writer PID",
      process.processIdentifier)
    guard ids == Array(Set(ids)).sorted(), ids.count == values.count, ids.last == 10 else {
      throw Failure.mismatch
    }
    if interval == 100 {
      guard !rapid || ids == Array(1...10) else { throw Failure.mismatch }
      return
    }
    guard ids == Array(1...10) else { throw Failure.mismatch }
    history.policy.paused = true
    try Clipboard(clipboard.board).copy(.text("ignored"))
    try await Task.sleep(for: .seconds(2))
    history.policy.paused = false
    try await Task.sleep(for: .seconds(2))
    await history.flush()
    guard try await history.store.list().map(\.id) == values.map(\.id) else {
      throw Failure.mismatch
    }
    print("Observer 10/10 in order. Paused item skipped after resuming.")
  }

  private static func search(_ clipboard: Clipboard) async throws {
    let suite = UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suite) else { throw Failure.board }
    let history = HistoryService(
      defaults: defaults, clipboard: clipboard, store: HistoryStore(url: nil))
    defer {
      history.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    let model = HistoryModel(history: history, pins: PinBoard(clipboard: clipboard))
    let prefix = String(repeating: "示例", count: 2500)
    for i in 0..<100 { try await history.store.record(.text(prefix + "item-\(1000 + i)")) }
    await model.load()
    guard model.rows.count == 100 else { throw Failure.mismatch }
    var times: [Double] = []
    for i in 0..<100 {
      let query = "item-\(1000 + i)"
      let start = ProcessInfo.processInfo.systemUptime
      model.query = query
      await model.searchTask?.value
      guard model.results.count == 1, let row = model.current,
        model.matches[row.id]?.excerpt == query
      else { throw Failure.mismatch }
      times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
    }
    times.sort()
    print(
      "100/100 searches across 100 long rows. Query to model results in ms. Median", times[49],
      "p95", times[94], "max", times[99])
  }
}
