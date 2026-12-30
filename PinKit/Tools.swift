import Carbon.HIToolbox
import SwiftUI

enum UtilityError: LocalizedError {
  case empty, noText, recognitionFailed
  var errorDescription: String? {
    switch self {
    case .empty: tr("请输入内容。")
    case .recognitionFailed: tr("识字服务未能完成请求，请重试。")
    case .noText: tr("选区内没有识别到文字，请调整范围。")
    }
  }
}

enum ColorSampler {
  static func hex(_ image: CGImage, at point: CGPoint) throws -> String {
    try value(image, at: point, format: .hex)
  }

  static func value(_ image: CGImage, at point: CGPoint, format: ColorFormat) throws -> String {
    let x = max(0, min(Int(point.x), image.width - 1))
    let y = max(0, min(Int(point.y), image.height - 1))
    guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
      let ctx = Renderer.bitmap(width: 1, height: 1), let data = ctx.data
    else { throw CaptureError.render }
    ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    return format.string(red: bytes[0], green: bytes[1], blue: bytes[2])
  }
}

@MainActor final class TextTools: ObservableObject {
  @Published private var job: Task<String, Error>?
  var formatting: Bool { job != nil }
  private let jsonID = UUID()
  @Published private var jsonCanRecord = true
  @Published var json = "" {
    willSet {
      cancelFormatting()
      if editingJSON { failure = nil }
    }
  }
  private struct OCRDraft {
    let id = UUID()
    let original: String
    var canRecord: Bool
    var text: String
    var modified: Bool { !text.utf8.elementsEqual(original.utf8) }
  }

  @Published private var drafts = [OCRDraft(original: "", canRecord: true, text: "")]
  @Published var selectedDraft = 0 { didSet { if !editingJSON { failure = nil } } }
  var draftCount: Int { drafts.count }
  var draftID: UUID { editingJSON ? jsonID : drafts[selectedDraft].id }
  var hasOCR: Bool { draftCount > 1 || !result.isEmpty || !drafts[selectedDraft].original.isEmpty }
  var canRestore: Bool { drafts[selectedDraft].modified }
  var canRecord: Bool { editingJSON ? jsonCanRecord : drafts[selectedDraft].canRecord }
  var result: String {
    get { drafts[selectedDraft].text }
    set { receiveOCR(newValue, canRecord: drafts[selectedDraft].canRecord) }
  }

  func restrictRecording() {
    if editingJSON { jsonCanRecord = false } else { drafts[selectedDraft].canRecord = false }
  }

  func receiveOCR(_ text: String, canRecord: Bool) {
    let incoming = OCRDraft(original: text, canRecord: canRecord, text: text)
    selectedDraft = 0
    drafts = [incoming] + drafts.filter(\.modified)
  }

  func restoreOriginal() { content = drafts[selectedDraft].original }

  func mergeLines() {
    let lines = result.split(whereSeparator: \.isNewline)
    var merged = ""
    for line in lines {
      let part = line.trimmingCharacters(in: .whitespaces)
      guard !part.isEmpty else { continue }
      if let left = merged.last, let right = part.first,
        !left.unicodeScalars.contains(where: { $0.properties.isIdeographic }),
        !right.unicodeScalars.contains(where: { $0.properties.isIdeographic }),
        !right.isPunctuation
      {
        merged.append(" ")
      }
      merged += part
    }
    content = merged
  }

  func cleanSpaces() {
    content = result.replacingOccurrences(
      of: #"(?m)^\h+|\h+$"#, with: "", options: .regularExpression
    ).replacingOccurrences(of: #"\h+"#, with: " ", options: .regularExpression)
  }

  @Published var editingJSON = true {
    willSet {
      cancelFormatting()
      failure = nil
    }
  }
  @Published var failure: Error?
  var message: String? { failure?.localizedDescription }
  #if DEBUG
    fileprivate(set) var hintFrame = CGRect.zero
    fileprivate(set) var errorFrame = CGRect.zero
  #endif
  let clipboard: Clipboard
  init(_ clipboard: Clipboard) { self.clipboard = clipboard }
  var content: String {
    get { editingJSON ? json : result }
    set {
      if editingJSON { json = newValue } else { drafts[selectedDraft].text = newValue }
      failure = nil
    }
  }

  func cancelFormatting() {
    guard let job else { return }
    job.cancel()
    self.job = nil
  }

  func copyCurrent() -> Bool {
    guard !formatting else { return false }
    do {
      guard !content.isEmpty else { throw UtilityError.empty }
      try copyText(content)
      failure = nil
      return true
    } catch {
      failure = error
      return false
    }
  }

  func copyText(_ text: String) throws {
    var clip = Clip.text(text)
    clip.canRecord = canRecord
    try clipboard.copy(clip, record: canRecord)
  }

  func apply(format: Bool, copy: Bool, compact: Bool = false) async -> Bool {
    guard !Task.isCancelled else { return false }
    guard format else { return copy && copyCurrent() }
    guard !formatting else { return false }
    let original = content
    let change = copy ? clipboard.board.changeCount : nil
    do {
      guard !original.isEmpty else { throw UtilityError.empty }
      try Task.checkCancellation()
      guard editingJSON else { return false }
      failure = nil
      let pending = Task.detached(priority: .userInitiated) {
        try JSONFormatter.format(original, compact: compact)
      }
      job = pending
      let result = await withTaskCancellationHandler {
        await pending.result
      } onCancel: {
        pending.cancel()
      }
      guard job == pending else { return false }
      job = nil
      try Task.checkCancellation()
      json = try result.get()
      if copy {
        guard clipboard.board.changeCount == change else { throw ClipboardError.changed }
        try copyText(content)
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

enum EditorOrigin {
  case standalone, selection, regions, history, pin
  var backLabel: String {
    switch self {
    case .standalone: tr("取消")
    case .selection: tr("返回选区")
    case .regions: tr("返回选字")
    case .history: tr("返回历史")
    case .pin: tr("返回贴图")
    }
  }
}

struct TextToolView: View {
  @ObservedObject private var language = LanguageSettings.shared
  @ObservedObject var tools: TextTools
  var back: () -> Void
  var commit: () -> Void
  var origin: EditorOrigin
  @FocusState private var focused: Bool
  private func format(compact: Bool) {
    Task { _ = await tools.apply(format: true, copy: false, compact: compact) }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if !tools.editingJSON, tools.draftCount > 1 {
        Picker(tr("识字结果"), selection: $tools.selectedDraft) {
          Text(tr("最新识字结果")).tag(0)
          ForEach(1..<tools.draftCount, id: \.self) { index in
            Text(tr("草稿 %d", index)).tag(index)
          }
        }.labelsHidden().fixedSize()
      }
      DraftEditor(tools: tools)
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
      if let message = tools.message {
        Text(message).foregroundStyle(Color.issueText)
          #if DEBUG
            .onGeometryChange(for: CGRect.self) {
              $0.frame(in: .named("textTool"))
            } action: {
              tools.errorFrame = $0
            }
          #endif
      }
      if tools.message == nil {
        Text(origin == .history ? tr("不修改原记录") : tr("草稿仅保留到退出"))
          .font(.callout).foregroundStyle(Color.supportingText).lineLimit(2)
          #if DEBUG
            .onGeometryChange(for: CGRect.self) {
              $0.frame(in: .named("textTool"))
            } action: {
              tools.hintFrame = $0
            }
          #endif
      }
      HStack(spacing: 8) {
        Button(origin.backLabel, action: back).help(tr("返回，不复制  Esc"))
        Spacer()
        if tools.formatting {
          ProgressView().controlSize(.small).accessibilityLabel(tr("格式化中…"))
          Button(tr("停止格式化"), action: tools.cancelFormatting)
        } else if tools.editingJSON {
          Button(tr("格式化")) { format(compact: false) }
          Button(tr("压缩")) { format(compact: true) }
        } else {
          Menu(tr("整理")) {
            Button(tr("合并换行"), action: tools.mergeLines)
            Button(tr("整理空格"), action: tools.cleanSpaces)
            Button(tr("恢复原文"), action: tools.restoreOriginal).disabled(!tools.canRestore)
          }.fixedSize()
        }
        Button(tr("复制并关闭  ⌘↩"), action: commit)
          .help(tr("⌘C 复制选中内容"))
          .primaryAction().disabled(tools.formatting || tools.content.isEmpty)
      }
    }.frame(minWidth: 490, minHeight: 250).padding(InteractionStyle.panelInset)
      .coordinateSpace(name: "textTool")
      .onAppear { focused = true }
  }
}

final class TextToolPanel: NSPanel {
  private let tools: TextTools
  private let origin: EditorOrigin
  var onReturn: ((Bool) -> Void)?
  private var copied = false

  init(tools: TextTools, origin: EditorOrigin = .standalone) {
    self.origin = origin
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
      rootView: TextToolView(
        tools: tools, back: { [weak self] in self?.close() },
        commit: { [weak self] in self?.commit() }, origin: origin))
    setContentSize(.init(width: 560, height: 360))
    center()
  }
  @objc private func refreshLanguage() {
    title = tools.editingJSON ? tr("编辑 JSON") : origin == .history ? tr("编辑副本") : tr("编辑文字")
  }
  func commit() {
    guard isVisible, (firstResponder as? NSTextView)?.hasMarkedText() != true,
      tools.copyCurrent()
    else { return }
    copied = true
    close()
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if (firstResponder as? NSTextView)?.hasMarkedText() == true {
      return super.performKeyEquivalent(with: event)
    }
    let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
    if flags == .command && (event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter) {
      if !event.isARepeat { commit() }
      return true
    }
    if flags.isEmpty && event.keyCode == kVK_Escape {
      if !event.isARepeat { cancelOperation(nil) }
      return true
    }
    return handleEditingKey(event) || super.performKeyEquivalent(with: event)
  }
  override func cancelOperation(_ sender: Any?) {
    if tools.formatting { tools.cancelFormatting() } else { close() }
  }
  override func close() {
    let callback = onReturn
    onReturn = nil
    tools.cancelFormatting()
    super.close()
    contentViewController = nil
    callback?(copied)
  }
}

private final class NoticeContent<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor final class Notice {
  private(set) var panel: NSPanel?
  #if DEBUG
    private(set) var actionFrame = CGRect.zero
  #endif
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
    let content = NoticeContent(
      rootView: HStack(spacing: 12) {
        Text(text).lineLimit(2)
        if let open {
          Button { [weak self] in
            self?.dismiss()
            open()
          } label: {
            Text(tr("编辑")).fontWeight(.semibold).foregroundStyle(.white)
              .padding(.horizontal, 12).padding(.vertical, 6)
              .background(Color(nsColor: InteractionStyle.primary), in: Capsule())
              .contentShape(Capsule())
          }.buttonStyle(.plain)
            #if DEBUG
              .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named("notice"))
              } action: { [weak self] in
                self?.actionFrame = $0
              }
            #endif
        }
      }.padding(.leading, 16).padding(.trailing, open == nil ? 16 : 6).padding(
        .vertical, open == nil ? 10 : 6
      ).frame(maxWidth: 420)
        .background(.background.opacity(0.8), in: Capsule())
        .floatingControls(radius: 20).padding(6).coordinateSpace(name: "notice"))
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
    p.becomesKeyOnlyIfNeeded = true
    p.animationBehavior = .none
    p.ignoresMouseEvents = open == nil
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
    #if DEBUG
      actionFrame = .zero
    #endif
    timeout?.cancel()
    timeout = nil
    panel?.close()
    panel = nil
  }
}
