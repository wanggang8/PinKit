import AppKit

@main @MainActor struct StressProbe {
  enum Failure: Error { case setup, mismatch, retained }
  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task {
      do {
        print("Start", Date(), ProcessInfo.processInfo.processIdentifier)
        try await run()
        try await Task.sleep(for: .seconds(60))
        guard !NSApp.windows.contains(where: { $0 is PinWindow || $0 is HistoryWindow }) else {
          throw Failure.retained
        }
        print(
          "After 60 seconds", try footprint(), "host peak", try footprint(true), "windows 0", Date()
        )
        exit(0)
      } catch {
        print("FAILED", error)
        exit(1)
      }
    }
    app.run()
  }
  static func footprint(_ peak: Bool = false) throws -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
    let status = withUnsafeMutablePointer(to: &info) { ptr in
      ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    guard status == KERN_SUCCESS else { throw Failure.setup }
    return peak ? UInt64(info.ledger_phys_footprint_peak) : info.phys_footprint
  }
  static func make(_ number: Int) throws -> Clip {
    let r = CGRect(x: 0, y: 0, width: 3840, height: 2160)
    guard let target = Renderer.bitmap(width: 3840, height: 2160), let region = Selection(r) else {
      throw Failure.setup
    }
    target.setFillColor(CGColor(srgbRed: 0.8, green: CGFloat(number) / 100, blue: 0.9, alpha: 1))
    target.fill(r)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: target, flipped: false)
    ("PIN KIT 2026" as NSString).draw(
      at: CGPoint(x: 190, y: 1320),
      withAttributes: [.font: NSFont.systemFont(ofSize: 204), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    guard let image = target.makeImage() else { throw Failure.setup }
    return Clip(kind: .capture, data: try Renderer.png(image, selection: region))
  }
  static func run() async throws {
    let id = UUID().uuidString
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(id)
    let board = NSPasteboard.withUniqueName()
    guard let defaults = UserDefaults(suiteName: id), let screen = NSScreen.screens.last else {
      throw Failure.setup
    }
    let store = HistoryStore(url: path.appendingPathComponent("history.sqlite"))
    let clipboard = Clipboard(board)
    let history = HistoryService(defaults: defaults, clipboard: clipboard, store: store)
    var pinned: [PinWindow] = []
    defer {
      history.stop()
      for p in pinned { p.close() }
      defaults.removePersistentDomain(forName: id)
      board.releaseGlobally()
      try? FileManager.default.removeItem(at: path)
    }
    var originals = [Data]()
    for i in 0..<100 {
      let clip = try autoreleasepool { try make(i) }
      try await store.record(clip)
      if i < 3 {
        let p = try PinWindow(clip: clip, screen: screen, offset: i, clipboard: clipboard)
        p.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        p.ignoresMouseEvents = true
        p.orderBack(nil)
        pinned.append(p)
        originals.append(clip.data)
      }
    }
    print("100 images, 3 pins bytes", try footprint(), "host peak", try footprint(true))
    let panel = HistoryWindow(history: history, pins: PinBoard(clipboard: clipboard))
    await panel.model.load()
    panel.level = .normal
    panel.ignoresMouseEvents = true
    panel.orderBack(nil)
    guard panel.model.results.count == 100 else { throw Failure.mismatch }
    for row in panel.model.results {
      panel.model.selected = row.id
      let thumb = try await store.thumbnail(row.id, size: 100)
      guard thumb.width == 100 else { throw Failure.mismatch }
      try await Task.sleep(for: .milliseconds(16))
    }
    print("100 thumbnails", try footprint(), "host peak", try footprint(true))
    let recognizer = TextRecognizer()
    for i in 0..<6 {
      let clip = pinned[i % 3].clip
      let image = try clip.image()
      guard image.width == 3840, image.height == 2160, clip.data == originals[i % 3] else {
        throw Failure.mismatch
      }
      let task = Task {
        if CommandLine.arguments.contains("--clip") {
          return try await recognizer.recognize(clip)
        }
        return try await recognizer.recognize(
          image, rect: CGRect(x: 0, y: 0, width: 3840, height: 2160))
      }
      let cancel = i.isMultiple(of: 2)
      if cancel { task.cancel() }
      do {
        let text = try await task.value
        guard !cancel && text.contains("2026") else { throw Failure.mismatch }
      } catch is CancellationError { guard cancel else { throw Failure.mismatch } }
      print("OCR", i, "cancelled", cancel, try footprint(), "host peak", try footprint(true))
    }
    panel.close()
    guard panel.model.rows.isEmpty, board.pasteboardItems?.isEmpty != false else {
      throw Failure.mismatch
    }
  }
}
