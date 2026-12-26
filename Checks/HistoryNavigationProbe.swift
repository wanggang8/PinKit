import AppKit

@MainActor @main struct HistoryNavigationProbe {
  enum Failure: Error { case setup, wrongResult, wrongImage }

  private static var milliseconds: Double { ProcessInfo.processInfo.systemUptime * 1000 }

  static func main() async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let name = UUID().uuidString
    guard let defaults = UserDefaults(suiteName: name) else { throw Failure.setup }
    let board = NSPasteboard.withUniqueName()
    let clipboard = Clipboard(board)
    let history = HistoryService(
      defaults: defaults, clipboard: clipboard, store: HistoryStore(url: nil))
    let pins = PinBoard(clipboard: clipboard)
    defer {
      history.stop()
      board.releaseGlobally()
      defaults.removePersistentDomain(forName: name)
    }
    var samples: [String: [Double]] = [:]
    for length in [56, 3900, 5000] {
      let model = HistoryModel(history: history, pins: pins)
      let prefix = String(repeating: "示例", count: length / 2)
      for i in 0..<100 { try await history.store.record(.text(prefix + "item-\(1000 + i)")) }
      await model.load()
      guard model.rows.count == 100 else { throw Failure.setup }
      for i in 0..<24 {
        let query = "item-\(1000 + i)"
        let start = milliseconds
        model.query = query
        let returned = milliseconds
        await model.searchTask?.value
        let end = milliseconds
        guard model.results.count == 1, let row = model.current,
          model.matches[row.id]?.excerpt == query
        else { throw Failure.wrongResult }
        samples["input-\(length)", default: []].append(returned - start)
        samples["results-\(length)", default: []].append(end - start)
      }
      model.close()
      try await history.store.clear()
    }

    let bounds = CGRect(x: 0, y: 0, width: 3840, height: 2160)
    guard let canvas = Renderer.bitmap(width: 3840, height: 2160) else { throw Failure.setup }
    var colors: [String] = []
    for x in 0..<3 {
      canvas.setFillColor(CGColor(srgbRed: CGFloat(x) / 3, green: 0.35, blue: 0.64, alpha: 1))
      canvas.fill(bounds)
      for i in 0..<200 {
        canvas.setFillColor(
          CGColor(srgbRed: 0.4, green: CGFloat(i % 20) / 20, blue: 0.96, alpha: 1))
        canvas.fill(CGRect(x: 100, y: 10 * i, width: 1450 + i * 10, height: 8))
      }
      guard let image = canvas.makeImage() else { throw Failure.setup }
      colors.append(try ColorSampler.hex(image, at: .zero))
      try await history.store.record(Clip(kind: .capture, data: try Renderer.encodePNG(image)))
    }
    let model = HistoryModel(history: history, pins: pins)
    defer { model.close() }
    await model.load()
    guard model.rows.count == colors.count else { throw Failure.setup }
    for i in 0..<24 {
      let index = i % colors.count
      let start = milliseconds
      model.selected = model.rows[index].id
      guard let row = model.current else { throw Failure.wrongResult }
      let image = try await model.thumbnail(row.id, size: 620)
      let color = try ColorSampler.hex(image, at: .zero)
      let end = milliseconds
      guard image.width == 620, color == colors[colors.count - 1 - index] else {
        throw Failure.wrongImage
      }
      samples[i < colors.count ? "firstPreview" : "revisit", default: []].append(end - start)
    }
    print(String(decoding: try JSONEncoder().encode(samples), as: UTF8.self))
  }
}
