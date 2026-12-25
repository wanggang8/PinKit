import SwiftUI

enum UtilityError: LocalizedError {
  case empty, invalidJSON, noText, recognitionFailed
  var errorDescription: String? {
    switch self {
    case .empty: tr("请输入内容。")
    case .invalidJSON: tr("JSON 无效，请检查括号、双引号和逗号。")
    case .recognitionFailed: tr("识字服务未能完成请求，请重试。")
    case .noText: tr("选区内没有识别到文字，请调整范围。")
    }
  }
}

enum JSONFormatter {
  // Validate syntax, then indent the original tokens to preserve duplicate keys and number spelling.
  static func format(_ source: String) throws -> String {
    try Task.checkCancellation()
    guard
      source.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) })
    else {
      throw UtilityError.empty
    }
    do {
      try autoreleasepool {
        _ = try JSONSerialization.jsonObject(with: Data(source.utf8), options: .fragmentsAllowed)
      }
    } catch {
      throw UtilityError.invalidJSON
    }
    try Task.checkCancellation()
    // JSON punctuation is ASCII. Copy string bytes verbatim, including escapes and UTF-8.
    var output = [UInt8]()
    output.reserveCapacity(source.utf8.count)
    var depth = 0
    var inString = false
    var escaped = false
    var previous: UInt8 = 0
    func newline() {
      output.append(UInt8(ascii: "\n"))
      output.append(contentsOf: repeatElement(UInt8(ascii: " "), count: depth * 2))
    }
    for c in source.utf8 {
      if output.count.isMultiple(of: 16384) { try Task.checkCancellation() }
      if inString {
        output.append(c)
        if escaped {
          escaped = false
        } else if c == UInt8(ascii: "\\") {
          escaped = true
        } else if c == UInt8(ascii: "\"") {
          inString = false
          previous = c
        }
        continue
      }
      if c == UInt8(ascii: " ") || c == UInt8(ascii: "\r") || c == UInt8(ascii: "\n")
        || c == UInt8(ascii: "\t")
      {
        continue
      }
      let open = previous == UInt8(ascii: "{") || previous == UInt8(ascii: "[")
      if c == UInt8(ascii: "}") || c == UInt8(ascii: "]") {
        guard depth > 0 && previous != UInt8(ascii: ",") else { throw UtilityError.invalidJSON }
        depth -= 1
        if !open { newline() }
      } else if open || previous == UInt8(ascii: ",") {
        newline()
      }
      output.append(c)
      switch c {
      case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
      case UInt8(ascii: "\""): inString = true
      case UInt8(ascii: ":"): output.append(UInt8(ascii: " "))
      default: break
      }
      previous = c
    }
    return String(decoding: output, as: UTF8.self)
  }
}

enum ColorSampler {
  static func hex(_ image: CGImage, at point: CGPoint) throws -> String {
    let x = max(0, min(Int(point.x), image.width - 1))
    let y = max(0, min(Int(point.y), image.height - 1))
    guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
      let ctx = Renderer.bitmap(width: 1, height: 1), let data = ctx.data
    else { throw CaptureError.render }
    ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    return String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
  }
}

@MainActor final class TextTools: ObservableObject {
  @Published private var job: Task<String, Error>?
  var formatting: Bool { job != nil }
  @Published var json = "" { willSet { cancelFormatting() } }
  @Published var result = ""
  @Published var editingJSON = true { willSet { cancelFormatting() } }
  @Published var failure: Error?
  var message: String? { failure?.localizedDescription }
  let clipboard: Clipboard
  init(_ clipboard: Clipboard) { self.clipboard = clipboard }
  var content: String {
    get { editingJSON ? json : result }
    set {
      if editingJSON { json = newValue } else { result = newValue }
      failure = nil
    }
  }

  func cancelFormatting() {
    guard let job else { return }
    job.cancel()
    self.job = nil
  }

  func apply(format: Bool, copy: Bool) async -> Bool {
    guard !formatting else { return false }
    let original = content
    let change = copy ? clipboard.board.changeCount : nil
    do {
      guard !original.isEmpty else { throw UtilityError.empty }
      if format {
        let pending = Task.detached(priority: .userInitiated) { try JSONFormatter.format(original) }
        job = pending
        let result = await pending.result
        guard job == pending else { return false }
        job = nil
        try Task.checkCancellation()
        json = try result.get()
      }
      if copy {
        guard clipboard.board.changeCount == change else { throw ClipboardError.changed }
        try clipboard.copy(.text(content))
      }
      failure = nil
      return true
    } catch is CancellationError {
      return false
    } catch {
      failure = error
      return false
    }
  }
}

struct TextToolView: View {
  @ObservedObject private var language = LanguageSettings.shared
  @ObservedObject var tools: TextTools
  var close: () -> Void
  @FocusState private var focused: Bool
  private func run(format: Bool, copy: Bool) {
    Task {
      if await tools.apply(format: format, copy: copy), copy { close() }
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      TextEditor(text: $tools.content)
        .font(tools.editingJSON ? .system(size: 14, design: .monospaced) : .body)
        .focused($focused)
        .accessibilityLabel(tools.editingJSON ? tr("JSON 原文") : tr("识字结果"))
        .padding(8).background(
          Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 10)
            .stroke(
              focused ? Color.accentColor : Color(nsColor: .separatorColor),
              lineWidth: focused ? 2 : 1
            )
            .allowsHitTesting(false)
        }
      if let message = tools.message { Text(message).foregroundStyle(Color.issueText) }
      HStack {
        Text(tr("草稿仅保留到退出")).font(.callout).foregroundStyle(Color.supportingText)
        Spacer()
        if tools.editingJSON {
          Button(tools.formatting ? tr("格式化中…") : tr("格式化")) { run(format: true, copy: false) }
          Button(tr("原样复制")) { run(format: false, copy: true) }
        }
        Button(tools.editingJSON ? tr("格式化并复制") : tr("复制")) {
          run(format: tools.editingJSON, copy: true)
        }.primaryAction()
      }.disabled(tools.formatting)
    }.frame(minWidth: 490, minHeight: 250).padding(16).onAppear { focused = true }
  }
}

final class TextToolPanel: NSPanel {
  private let tools: TextTools
  init(tools: TextTools) {
    self.tools = tools
    super.init(
      contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered,
      defer: false)
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshLanguage), name: LanguageSettings.changed, object: nil)
    refreshLanguage()
    isReleasedWhenClosed = false
    level = .pinKitDialog
    contentViewController = NSHostingController(
      rootView: TextToolView(tools: tools) { [weak self] in self?.close() })
    setContentSize(.init(width: 560, height: 360))
    center()
  }
  @objc private func refreshLanguage() { title = tools.editingJSON ? tr("格式化 JSON") : tr("识字结果") }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    handleEditingKey(event) || super.performKeyEquivalent(with: event)
  }
  override func cancelOperation(_ sender: Any?) { close() }
  override func close() {
    tools.cancelFormatting()
    super.close()
    contentViewController = nil
  }
}

@MainActor final class Notice {
  private(set) var panel: NSPanel?
  private var timeout: Task<Void, Never>?

  static func frame(near controls: CGRect, selection: CGRect?, visible: CGRect, fallback: CGRect)
    -> CGRect
  {
    let safe = visible.insetBy(dx: 8, dy: 8)
    let x = max(safe.minX, min(controls.midX - fallback.width / 2, safe.maxX - fallback.width))
    let below = CGRect(
      x: x, y: controls.minY - fallback.height - 8, width: fallback.width, height: fallback.height)
    let above = CGRect(x: x, y: controls.maxY + 8, width: fallback.width, height: fallback.height)
    let bottom = CGRect(
      x: fallback.minX, y: visible.minY + 18, width: fallback.width, height: fallback.height)
    let candidates = [below, above, fallback, bottom].filter {
      safe.contains($0) && !$0.intersects(controls)
    }
    return candidates.first { !(selection?.intersects($0) ?? false) } ?? candidates.first
      ?? fallback
  }

  func show(_ text: String, near canvas: CaptureView? = nil, open: (() -> Void)? = nil) {
    dismiss()
    let content = NSHostingView(
      rootView: HStack(spacing: 12) {
        Text(text).lineLimit(2)
        if let open {
          Button { [weak self] in
            self?.dismiss()
            open()
          } label: {
            Text(tr("查看与编辑")).fontWeight(.semibold).foregroundStyle(.white)
              .padding(.horizontal, 12).padding(.vertical, 6)
              .background(Color(red: 0.03, green: 0.33, blue: 0.74), in: Capsule())
          }.buttonStyle(.plain)
        }
      }.padding(.leading, 16).padding(.trailing, open == nil ? 16 : 6).padding(
        .vertical, open == nil ? 10 : 6
      ).frame(maxWidth: 420)
        .floatingControls(radius: 20).padding(6))
    guard
      let screen = canvas?.window?.screen ?? NSScreen.screens.first(where: {
        $0.frame.contains(NSEvent.mouseLocation)
      })
        ?? NSScreen.main
    else { return }
    let size = content.fittingSize
    var frame = NSRect(
      x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 18,
      width: size.width, height: size.height)
    if let canvas, let window = canvas.window, window.isVisible {
      canvas.layoutSubtreeIfNeeded()
      if !canvas.toolbar.isHidden {
        let controls = window.convertToScreen(canvas.convert(canvas.toolbar.frame, to: nil))
        frame = Self.frame(
          near: controls, selection: canvas.selectionInScreen, visible: screen.visibleFrame,
          fallback: frame)
      }
    }
    let p = NSPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    p.level = .popUpMenu
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.contentView = content
    p.orderFrontRegardless()
    panel = p
    timeout = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(open == nil ? 2 : 5)) } catch { return }
      self?.dismiss()
    }
  }
  func dismiss() {
    timeout?.cancel()
    timeout = nil
    panel?.close()
    panel = nil
  }
}
