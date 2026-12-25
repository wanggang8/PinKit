import AppKit
import Carbon.HIToolbox

final class CaptureView: NSView, NSTextFieldDelegate {
  let frameImage: FrozenDisplay
  var onOCR: (Selection) -> Void = { _ in }
  var onColor: (String?) -> Void = { _ in }
  private var samplePoint: CGPoint?
  var picking: Bool { purpose == .color }
  var purpose: CaptureController.Purpose = .capture {
    didSet {
      window?.acceptsMouseMovedEvents = picking
      samplePoint = nil
      invalidate()
    }
  }
  var onCancel: () -> Void = {}
  var onScroll: () -> Void = {}
  var onSelection: () -> Void = {}
  var onOutput: (Selection, CaptureController.Destination) -> Void = { _, _ in }
  var onVisibility: () -> Void = {}
  private(set) var editor = Editor()
  private var tool = Tool.move
  private var ink = Ink.red
  private let bar = CaptureBar()
  var moreMenu: () -> NSMenu? {
    get { bar.moreMenu }
    set { bar.moreMenu = newValue }
  }
  private(set) lazy var toolbar = ToolbarSurface(controls: bar, radius: 22)
  private var manualPosition: CGPoint?
  private var typing: NSTextField?
  private var anchor = CGPoint.zero
  private var holdingSpace = false
  private(set) var hiddenTools = false
  enum Operation: String {
    case refreshing = "正在重新截图…"
    case recognizing = "正在识字…"
    case exporting = "正在生成 PNG…"
  }
  var operation: Operation? {
    didSet {
      typing?.isEditable = operation != .refreshing
      if operation == .refreshing { cancelGesture() } else { invalidate() }
    }
  }
  var busy: Bool { operation != nil }
  private var canEdit: Bool { !picking && !busy && gesture == nil && typing == nil }
  private(set) var longImage = false
  var hasEdits: Bool { longImage || editor.hasMarks || typing?.stringValue.isEmpty == false }

  private enum Gesture {
    case select, move
    case resize(Handle)
    case draw
  }
  private var gesture: Gesture?
  private var origin = CGPoint.zero
  private var preview: Selection?
  private var draft: Annotation?
  private var selection: Selection? { gesture == nil ? editor.selection : preview }
  var selectionInScreen: CGRect? {
    guard let window, let selection else { return nil }
    return window.convertToScreen(convert(space.viewRect(selection.rect), to: nil))
  }
  private var imageSize: CGSize {
    CGSize(width: frameImage.image.width, height: frameImage.image.height)
  }
  private var scrollOffset: CGFloat = 0
  private var pageBounds: CGRect {
    let area = safeArea
    let header: CGFloat = 38
    let footer: CGFloat = area.width < 720 ? 98 : 60
    return CGRect(
      x: area.minX, y: area.minY + header, width: area.width,
      height: max(1, area.height - header - footer))
  }
  private var space: ImageSpace {
    guard longImage else { return ImageSpace(pixels: imageSize, bounds: bounds) }
    return ImageSpace(
      pixels: imageSize, bounds: pageBounds, scrollOffset: scrollOffset,
      pixelScale: frameImage.display.scale)
  }

  override func scrollWheel(with event: NSEvent) {
    guard longImage, gesture == nil, typing == nil, !busy else { return }
    let maximum = max(0, space.viewport.height - pageBounds.height)
    let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 28)
    let offset = min(maximum, max(0, scrollOffset - delta))
    guard scrollOffset != offset else { return }
    scrollOffset = offset
    invalidate()
  }
  private var safeArea: CGRect {
    var area = bounds.insetBy(dx: 8, dy: 8)
    if let window, let screen = window.screen {
      area = area.intersection(convert(window.convertFromScreen(screen.visibleFrame), from: nil))
    }
    return area
  }

  override var acceptsFirstResponder: Bool { true }
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  init(frame: FrozenDisplay) {
    frameImage = frame
    super.init(frame: CGRect(origin: .zero, size: frame.display.bounds.size))
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshLanguage), name: LanguageSettings.changed, object: nil)
    refreshLanguage()
    addSubview(toolbar)
    toolbar.isHidden = true
    bar.send = { [weak self] command in self?.perform(command) }
    bar.move = { [weak self] point in
      self?.manualPosition = point
      self?.invalidate()
    }
  }
  required init?(coder: NSCoder) { nil }

  @objc private func refreshLanguage() {
    setAccessibilityLabel(tr("截图画布，拖动框选，右键或 Esc 退出"))
    typing?.placeholderString = tr("输入标注文字")
    typing?.setAccessibilityLabel(tr("文字标注，回车确认"))
    invalidate()
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .crosshair)
    if let selection, tool == .move || holdingSpace {
      addCursorRect(space.viewRect(selection.rect), cursor: .openHand)
    }
    if !toolbar.isHidden { addCursorRect(toolbar.frame, cursor: .arrow) }
  }

  func selectLongImage() {
    longImage = true
    editor.commit(Selection(CGRect(origin: .zero, size: imageSize))!)
    invalidate()
  }

  func toggleTools() {
    hiddenTools.toggle()
    if hiddenTools { window?.makeFirstResponder(self) }
    invalidate()
  }

  private func invalidate() {
    needsDisplay = true
    needsLayout = true
    window?.invalidateCursorRects(for: self)
  }

  override func layout() {
    super.layout()
    toolbar.isHidden = !canEdit || hiddenTools || selection == nil
    guard let selection, !toolbar.isHidden else { return }
    setAccessibilityValue(
      tr(
        "选区 %@ 像素，%@", "\(Int(selection.rect.width)) × \(Int(selection.rect.height))",
        tr(tool.rawValue)))
    bar.update(tool, ink: ink, editor: editor, canScroll: !longImage)
    let r = space.viewRect(selection.rect)
    let safe = safeArea
    bar.fit(width: safe.width)
    let size = bar.frame.size
    if toolbar.frame.size != size { toolbar.setFrameSize(size) }
    let below = r.maxY + 14
    let above = r.minY - size.height - 14
    let y =
      below + size.height <= safe.maxY
      ? below : above >= safe.minY ? above : safe.maxY - size.height
    let anchor =
      longImage
      ? CGPoint(x: safe.midX - size.width / 2, y: safe.maxY - size.height)
      : CGPoint(x: r.maxX - size.width, y: y)
    let p = manualPosition ?? anchor
    toolbar.setFrameOrigin(
      CGPoint(
        x: max(safe.minX, min(p.x, safe.maxX - size.width)),
        y: max(safe.minY, min(p.y, safe.maxY - size.height))))
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    NSColor.black.setFill()
    bounds.fill()
    c.saveGState()
    c.translateBy(x: space.viewport.minX, y: space.viewport.minY)
    c.scaleBy(x: space.scale, y: space.scale)
    Renderer.draw(frameImage.image, selection: picking ? nil : selection, draft: draft, on: c)
    c.restoreGState()

    if picking {
      let y = sampleBand.minY
      if let p = samplePoint,
        let value = try? ColorSampler.hex(frameImage.image, at: space.pixel(p))
      {
        label(value + "   ·   " + tr("点击复制"), x: p.x + 12, y: y)
      } else {
        label(tr("点击取色，右键或 Esc 取消"), x: nil, y: y)
      }
      return
    }
    let mask = NSBezierPath(rect: bounds)
    mask.windingRule = .evenOdd
    if let selection { mask.appendRect(space.viewRect(selection.rect)) }
    NSColor.black.withAlphaComponent(0.45).setFill()
    mask.fill()
    guard let selection else {
      let ocr = purpose == .ocr || operation == .recognizing
      let hint =
        purpose == .scroll
        ? tr("框选滚动内容，避开固定栏   ·   Esc 取消")
        : ocr ? tr("框选识字区域   ·   右键或 Esc 取消") : tr("拖动框选截图区域   ·   右键或 Esc 取消")
      label(hint, x: nil, y: safeArea.minY + 26)
      return
    }
    let r = space.viewRect(selection.rect)
    NSColor.white.setStroke()
    NSBezierPath(rect: r).stroke()
    guard !hiddenTools else { return }
    NSColor.white.setFill()
    for handle in Handle.allCases {
      let p = handle.point(in: r)
      NSBezierPath(
        roundedRect: NSRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8), xRadius: 2, yRadius: 2
      ).fill()
    }
    let dimensions = "\(Int(selection.rect.width)) × \(Int(selection.rect.height))"
    if longImage {
      let info =
        space.viewport.height > pageBounds.height ? tr("%@   ·   滚动查看长图", dimensions) : dimensions
      label(operation.map { tr($0.rawValue) } ?? info, x: nil, y: safeArea.minY)
      return
    }
    let above = r.minY - 34
    let overlap =
      !toolbar.isHidden
      && toolbar.frame.intersects(CGRect(x: r.minX, y: above, width: 120, height: 26))
    label(
      operation.map { tr($0.rawValue) } ?? dimensions, x: r.minX,
      y: above < safeArea.minY || overlap ? r.minY + 8 : above)
  }

  private static let labelHeight: CGFloat = 26

  private var sampleBand: CGRect {
    let area = safeArea
    let y = samplePoint.map { max(area.minY, $0.y - Self.labelHeight - 12) } ?? area.minY + 22
    return CGRect(
      x: bounds.minX, y: min(y, area.maxY - Self.labelHeight),
      width: bounds.width, height: Self.labelHeight)
  }

  private func label(_ string: String, x: CGFloat?, y: CGFloat) {
    let area = safeArea
    let title = NSAttributedString(
      string: string,
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor.white,
      ])
    let w = ceil(title.size().width) + 18
    let r = CGRect(
      x: max(area.minX, min(x ?? (area.midX - w / 2), area.maxX - w)),
      y: min(y, area.maxY - Self.labelHeight), width: w, height: Self.labelHeight)
    NSColor(srgbRed: 0.08, green: 0.11, blue: 0.17, alpha: 1).setFill()
    NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
    title.draw(at: CGPoint(x: r.minX + 9, y: r.midY - title.size().height / 2))
  }

  override func mouseMoved(with event: NSEvent) {
    guard picking else { return }
    let point = convert(event.locationInWindow, from: nil)
    guard point != samplePoint else { return }
    setNeedsDisplay(sampleBand.integral)
    samplePoint = point
    setNeedsDisplay(sampleBand.integral)
  }

  override func mouseDown(with event: NSEvent) {
    guard !busy, commitText() else { return }
    if window?.isKeyWindow == false { window?.makeKey() }
    window?.makeFirstResponder(self)
    let point = convert(event.locationInWindow, from: nil)
    guard space.viewport.contains(point) else { return }
    origin = space.pixel(point)
    if picking {
      do { onColor(try ColorSampler.hex(frameImage.image, at: origin)) } catch {
        showError(error, title: tr("取色失败"))
      }
      return
    }
    preview = editor.selection
    if let previous = editor.selection {
      let r = space.viewRect(previous.rect)
      if holdingSpace {
        gesture = .move
      } else if !hiddenTools, let handle = Handle.hit(point, in: r) {
        gesture = .resize(handle)
      } else if !r.contains(point) {
        gesture = .select
      } else if tool == .move {
        if event.clickCount == 2 {
          output(.copy)
          return
        }
        gesture = .move
      } else if tool == .text {
        startText(at: point, selection: r)
        return
      } else {
        gesture = .draw
        draft = Annotation(tool: tool, ink: ink, width: 3 / space.scale, points: [origin])
      }
    } else {
      gesture = .select
    }
    invalidate()
  }

  override func mouseDragged(with event: NSEvent) {
    guard let gesture else { return }
    let p = space.pixel(convert(event.locationInWindow, from: nil))
    let delta = CGPoint(x: (p.x - origin.x).rounded(), y: (p.y - origin.y).rounded())
    switch gesture {
    case .select: preview = Selection(ImageSpace.rectangle(origin, p))
    case .move:
      preview = editor.selection
      preview?.move(by: delta, within: imageSize)
    case .resize(let handle):
      if let old = editor.selection {
        preview?.rect = handle.resize(old.rect, by: delta, within: imageSize)
      }
    case .draw:
      if tool == .pencil { draft?.points.append(p) } else { draft?.points = [origin, p] }
    }
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    guard let gesture else { return }
    mouseDragged(with: event)
    defer { cancelGesture() }
    guard var next = preview else { return }
    if let draft, let last = draft.points.last {
      guard hypot(last.x - origin.x, last.y - origin.y) >= 1 || draft.points.count > 3 else {
        return
      }
      next.add(draft)
    }
    editor.commit(next)
    if case .select = gesture {
      tool = .move
      manualPosition = nil
      hiddenTools = false
      onSelection()
    }
  }

  private func cancelGesture() {
    gesture = nil
    draft = nil
    preview = nil
    invalidate()
  }

  private func startText(at point: CGPoint, selection r: CGRect) {
    anchor = space.pixel(point)
    let w = min(300, max(120, r.width - 8))
    let field = NSTextField(
      frame: NSRect(
        x: max(4, min(point.x, bounds.maxX - w - 4, r.maxX - w)),
        y: max(safeArea.minY, min(point.y, r.maxY - 30)), width: w, height: 28))
    field.font = .systemFont(ofSize: 18)
    field.isAutomaticTextCompletionEnabled = false
    field.placeholderString = tr("输入标注文字")
    field.delegate = self
    field.setAccessibilityLabel(tr("文字标注，回车确认"))
    typing = field
    addSubview(field)
    window?.makeFirstResponder(field)
    invalidate()
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    if command == #selector(insertNewline(_:)) {
      _ = commitText()
      return true
    }
    if command == #selector(cancelOperation(_:)) {
      endText()
      return true
    }
    return false
  }

  private func commitText() -> Bool {
    guard let field = typing, var current = editor.selection else { return true }
    guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return false }
    let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.isEmpty {
      guard
        let mark = TextLayout.annotation(
          text, at: anchor, in: current.rect, scale: space.scale, ink: ink)
      else {
        let alert = NSAlert()
        alert.window.level = .pinKitDialog
        alert.messageText = tr("选区放不下这些文字")
        alert.informativeText = tr("请缩短文字，或取消输入后扩大选区。")
        alert.runModal()
        window?.makeFirstResponder(field)
        return false
      }
      current.add(mark)
      editor.commit(current)
    }
    endText()
    return true
  }

  private func endText() {
    typing?.removeFromSuperview()
    typing = nil
    window?.makeFirstResponder(self)
    invalidate()
  }

  private func perform(_ command: CaptureBar.Command) {
    guard !busy else { return }
    window?.makeFirstResponder(self)
    switch command {
    case .tool(let next): tool = next
    case .ink(let next): ink = next
    case .undo: editor.undo()
    case .redo: editor.redo()
    case .save: output(.save)
    case .ocr: recognizeSelection()
    case .scroll: if !longImage && commitText() { onScroll() }
    case .pin: output(.pin)
    case .copy: output(.copy)
    case .cancel: onCancel()
    }
    invalidate()
  }

  func recognizeSelection() {
    guard !busy, commitText(), let selection = editor.selection else { return }
    onOCR(selection)
  }

  func output(_ destination: CaptureController.Destination) {
    guard !busy, commitText(), let selection = editor.selection else { return }
    onOutput(selection, destination)
  }

  override func cancelOperation(_ sender: Any?) {
    if picking {
      onColor(nil)
    } else if busy {
      onCancel()
    } else if typing != nil {
      endText()
    } else if gesture != nil {
      cancelGesture()
    } else if tool != .move {
      tool = .move
      invalidate()
    } else {
      onCancel()
    }
  }
  override func rightMouseDown(with event: NSEvent) {
    if hiddenTools && canEdit {
      onVisibility()
    } else {
      cancelOperation(nil)
    }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if typing != nil { return window?.handleEditingKey(event) == true }
    guard canEdit, editor.selection != nil else { return false }
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    switch (event.keyCode, flags) {
    case (UInt16(kVK_ANSI_Z), .command): perform(.undo)
    case (UInt16(kVK_ANSI_Z), [.command, .shift]): perform(.redo)
    case (UInt16(kVK_ANSI_C), .command): perform(.copy)
    case (UInt16(kVK_ANSI_S), .command): perform(.save)
    default: return false
    }
    return true
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == kVK_Escape {
      cancelOperation(nil)
      return
    }
    guard canEdit,
      event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
      var current = editor.selection
    else { return }
    var d = CGPoint.zero
    switch Int(event.keyCode) {
    case kVK_Return, kVK_ANSI_KeypadEnter:
      if !event.isARepeat { output(.copy) }
      return
    case kVK_ANSI_P:
      if !event.isARepeat { output(.pin) }
      return
    case kVK_Space:
      holdingSpace = true
      invalidate()
      return
    case kVK_ANSI_H:
      if !event.isARepeat { onVisibility() }
      return
    case kVK_LeftArrow: d.x = -1
    case kVK_RightArrow: d.x = 1
    case kVK_UpArrow: d.y = -1
    case kVK_DownArrow: d.y = 1
    default:
      super.keyDown(with: event)
      return
    }
    if event.modifierFlags.contains(.shift) {
      current.rect = Handle.se.resize(current.rect, by: d, within: imageSize)
    } else {
      current.move(by: d, within: imageSize)
    }
    editor.commit(current)
    invalidate()
  }

  func endPan() {
    guard holdingSpace else { return }
    holdingSpace = false
    invalidate()
  }

  override func keyUp(with event: NSEvent) {
    if event.keyCode == kVK_Space {
      endPan()
    } else {
      super.keyUp(with: event)
    }
  }
}
