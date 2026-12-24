import SwiftUI
import Vision

enum UtilityError: LocalizedError {
  case empty, invalidJSON, noText
  var errorDescription: String? {
    switch self {
    case .empty: tr("请输入内容。")
    case .invalidJSON: tr("JSON 无效，请检查括号、双引号和逗号。")
    case .noText: tr("选区内没有识别到文字，请调整范围。")
    }
  }
}

enum JSONFormatter {
  // Validate syntax, then indent the original tokens to preserve duplicate keys and number spelling.
  static func format(_ source: String) throws -> String {
    let input = Data(source.utf8)
    guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw UtilityError.empty
    }
    do { _ = try JSONSerialization.jsonObject(with: input, options: .fragmentsAllowed) } catch {
      throw UtilityError.invalidJSON
    }
    var result = ""
    var depth = 0
    var inString = false
    var escaped = false
    var previous: Unicode.Scalar?
    func newline() { result += "\n" + String(repeating: "  ", count: depth) }
    for c in source.unicodeScalars {
      if inString {
        result.unicodeScalars.append(c)
        if escaped {
          escaped = false
        } else if c == "\\" {
          escaped = true
        } else if c == "\"" {
          inString = false
          previous = c
        }
        continue
      }
      if c == " " || c == "\r" || c == "\n" || c == "\t" { continue }
      let open = previous == "{" || previous == "["
      if c == "}" || c == "]" {
        guard depth > 0 && previous != "," else { throw UtilityError.invalidJSON }
        depth -= 1
        if !open { newline() }
      } else if open || previous == "," {
        newline()
      }
      result.unicodeScalars.append(c)
      if c == "{" || c == "[" { depth += 1 }
      if c == "\"" { inString = true }
      if c == ":" { result += " " }
      previous = c
    }
    return result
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

actor TextRecognizer {
  func recognize(_ image: CGImage, rect: CGRect) throws -> String {
    try Task.checkCancellation()
    guard let crop = image.cropping(to: rect) else { throw CaptureError.render }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    let supported = try request.supportedRecognitionLanguages()
    let languages = ["zh-Hans", "en-US"].filter { supported.contains($0) }
    if !languages.isEmpty { request.recognitionLanguages = languages }
    try VNImageRequestHandler(cgImage: crop, options: [:]).perform([request])
    try Task.checkCancellation()
    let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    guard !lines.isEmpty else { throw UtilityError.noText }
    return lines.joined(separator: "\n")
  }
}

@MainActor final class TextTools: ObservableObject {
  @Published var json = ""
  @Published var result = ""
  @Published var editingJSON = true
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

  func apply(format: Bool, copy: Bool) -> Bool {
    do {
      guard !content.isEmpty else { throw UtilityError.empty }
      if format { json = try JSONFormatter.format(json) }
      if copy { try clipboard.copy(.text(content)) }
      failure = nil
      return true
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
          Button(tr("格式化")) { _ = tools.apply(format: true, copy: false) }
          Button(tr("原样复制")) { if tools.apply(format: false, copy: true) { close() } }
        }
        Button(tools.editingJSON ? tr("格式化并复制") : tr("复制")) {
          if tools.apply(format: tools.editingJSON, copy: true) { close() }
        }.primaryAction()
      }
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
