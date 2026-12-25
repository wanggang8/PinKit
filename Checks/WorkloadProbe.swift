import AppKit

// Run in an optimized build. A queued main-actor task measures when the caller first yields.
@MainActor @main
struct WorkloadProbe {
  enum Failure: Error { case setup, mismatch }
  static func main() async throws {
    _ = NSApplication.shared
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = Clipboard(board)
    let bounds = CGRect(x: 0, y: 0, width: 3840, height: 2160)
    guard let c = Renderer.bitmap(width: 3840, height: 2160) else { throw Failure.setup }
    c.setFillColor(NSColor.systemBlue.cgColor)
    c.fill(bounds)
    guard let image = c.makeImage(),
      let tiff = NSBitmapImageRep(cgImage: image).representation(using: .tiff, properties: [:])
    else { throw Failure.setup }
    let item = NSPasteboardItem()
    board.clearContents()
    guard item.setData(tiff, forType: .tiff), board.writeObjects([item]) else {
      throw Failure.setup
    }

    try await sample("4K TIFF") {
      let clip = try await clipboard.readForPin()
      guard clip.kind == .image, try clip.image().width == 3840 else { throw Failure.mismatch }
    }
    let tools = TextTools(clipboard)
    let object = #""id":12345,"city":"Hangzhou""#
    let data = "[" + Array(repeating: "{" + object + "}", count: 34000).joined(separator: ",") + "]"
    try await sample("JSON \(data.utf8.count) B") {
      tools.json = data
      guard await tools.apply(format: true, copy: false), tools.json.hasPrefix("[\n") else {
        throw Failure.mismatch
      }
    }
  }

  static func sample(_ name: String, _ operation: () async throws -> Void) async throws {
    for i in 1...6 {
      let start = ProcessInfo.processInfo.systemUptime
      let turn = Task { @MainActor in ProcessInfo.processInfo.systemUptime }
      try await operation()
      let end = ProcessInfo.processInfo.systemUptime
      let yielded = await turn.value
      print(
        name, i, "main-ms", (min(yielded, end) - start) * 1000, "total-ms", (end - start) * 1000)
    }
  }
}
