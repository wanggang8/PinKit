import AppKit
import Carbon.HIToolbox

final class CaptureView: NSView, NSTextFieldDelegate {
  let frameImage: FrozenDisplay
  var onOCR: (Selection) -> Void = { _ in }
  var onEditOCR: (Selection) -> Void = { _ in }
  var onSelectOCR: (Selection) -> Void = { _ in }
  var onColor: (String?) -> Void = { _ in }
  var quickCopy = false
  private(set) var keepEditing = false
  private var hoverRegion: Selection?
  private var samplePoint: CGPoint?
  private var keyboardOrigin: CGPoint?
  private var colorFormat = ColorFormat.hex
  var picking: Bool { purpose == .color }
  var purpose: CaptureController.Purpose = .capture {
    didSet {
      window?.acceptsMouseMovedEvents = picking || (purpose == .capture && editor.selection == nil)
      hoverRegion = nil
      keyboardOrigin = nil
      colorFormat = .hex
      samplePoint = nil
      refreshLanguage()
    }
  }
  var onCancel: () -> Void = {}
  var onScroll: () -> Void = {}
  var onSelection: () -> Void = {}
  var onOutput: (Selection, CaptureController.Destination) -> Void = { _, _ in }
  var onVisibility: () -> Void = {}
  private(set) var editor = Editor()
  private var selectedIndex: Int?
  private var selectedMark: Annotation? {
    guard let selectedIndex, let selection, selection.marks.indices.contains(selectedIndex) else {
      return nil
    }
    return selection.marks[selectedIndex]
  }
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
  private var textDoesNotFit = false {
    didSet {
      typing?.setAccessibilityHelp(textDoesNotFit ? textFitHint : nil)
      needsDisplay = true
    }
  }
  private var textFitHint: String { tr("请缩短文字，或取消输入后扩大选区。") }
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
    case edit(Int, Annotation.Grip?)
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
  private var textRegions: TextRegions?
  func focusContent() {
    if let textRegions {
      window?.makeFirstResponder(textRegions)
    } else {
      window?.makeFirstResponder(self)
    }
  }
  var selectingText: Bool { textRegions != nil }
  func pickText(
    _ regions: [TextRecognizer.Region], deliver: @escaping (String, TextRegions.Action) -> Bool
  ) {
    guard !regions.isEmpty, selection != nil else { return }
    let picker = TextRegions(frame: bounds, regions: regions)
    picker.deliver = deliver
    picker.reveal = { [weak self] line in
      guard let self, longImage else { return }
      let box = pageBounds
      let delta = line.minY < box.minY ? line.minY - box.minY : max(0, line.maxY - box.maxY)
      if delta != 0 {
        scrollPage(to: scrollOffset + delta)
        layoutSubtreeIfNeeded()
      }
    }
    picker.onExit = { [weak self] in self?.endPickingText() }
    textRegions = picker
    addSubview(picker)
    invalidate()
    layoutSubtreeIfNeeded()
    window?.makeFirstResponder(picker)
  }
  func endPickingText() {
    guard let picker = textRegions else { return }
    picker.removeFromSuperview()
    textRegions = nil
    window?.makeFirstResponder(self)
    invalidate()
  }
  private var scrollOffset: CGFloat = 0
  private var textBounds: CGRect {
    guard let textRegions else { return bounds }
    var box = safeArea
    box.size.height = max(1, box.height - textRegions.reservedHeight)
    return box
  }
  private var pageBounds: CGRect {
    let area = safeArea
    let header: CGFloat = 38
    let footer: CGFloat = 98
    return CGRect(
      x: area.minX, y: area.minY + header, width: area.width,
      height: max(1, area.height - header - footer))
  }
  private var space: ImageSpace {
    guard longImage else { return ImageSpace(pixels: imageSize, bounds: textBounds) }
    return ImageSpace(
      pixels: imageSize, bounds: pageBounds, scrollOffset: scrollOffset,
      pixelScale: frameImage.display.scale)
  }

  override func scrollWheel(with event: NSEvent) {
    let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 28)
    scrollPage(to: scrollOffset - delta)
  }

  private func scrollPage(to position: CGFloat) {
    guard longImage, canEdit else { return }
    let maximum = max(0, space.viewport.height - pageBounds.height)
    let offset = min(maximum, max(0, position))
    guard scrollOffset != offset else { return }
    scrollOffset = offset
    if textRegions != nil { needsLayout = true }
    needsDisplay = true
    window?.invalidateCursorRects(for: self)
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
    bar.onResize = { [weak self] in self?.invalidate() }
    bar.send = { [weak self] command in self?.perform(command) }
    bar.move = { [weak self] point in
      self?.manualPosition = point
      self?.invalidate()
    }
  }
  required init?(coder: NSCoder) { nil }

  @objc private func refreshLanguage() {
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    switch purpose {
    case .capture: setAccessibilityLabel(tr("截图画布，Tab 切换窗口，回车选中，Esc 取消"))
    case .color: setAccessibilityLabel(tr("屏幕取色，方向键微调，回车复制，Esc 取消"))
    case .scroll: setAccessibilityLabel(tr("框选滚动内容，避开固定栏   ·   Esc 取消"))
    case .ocr: setAccessibilityLabel(tr("松手复制文字   ·   按住 ⌥ 松手先编辑   ·   Esc 取消"))
    }
    setAccessibilityValue(nil)
    typing?.placeholderString = tr("输入标注文字")
    typing?.setAccessibilityLabel(tr("文字标注，回车确认"))
    if textDoesNotFit { typing?.setAccessibilityHelp(textFitHint) }
    invalidate()
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .crosshair)
    if let selection, tool == .move || holdingSpace {
      addCursorRect(space.viewRect(selection.rect), cursor: .openHand)
    }
    if !toolbar.isHidden { addCursorRect(toolbar.frame, cursor: .arrow) }
  }

  func restoreRegion(_ region: Selection) {
    editor.commit(region)
    window?.acceptsMouseMovedEvents = false
    invalidate()
  }

  func makeDraft() throws -> CaptureDraft {
    try CaptureDraft(frame: frameImage, editor: editor, scrollOffset: scrollOffset)
  }
  func restoreDraft(_ draft: CaptureDraft) {
    longImage = true
    editor = draft.editor
    window?.acceptsMouseMovedEvents = false
    scrollPage(to: draft.scrollOffset)
    invalidate()
  }

  func selectLongImage() {
    longImage = true
    restoreRegion(Selection(CGRect(origin: .zero, size: imageSize))!)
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
    if let textRegions, let selection {
      toolbar.isHidden = true
      textRegions.area = space.viewRect(selection.rect)
      textRegions.clipArea = longImage ? pageBounds : textBounds
      textRegions.position(in: safeArea)
      return
    }
    toolbar.isHidden = !canEdit || hiddenTools || selection == nil
    guard let selection, !toolbar.isHidden else { return }
    setAccessibilityValue(
      tr(
        "选区 %@ 像素，%@", "\(Int(selection.rect.width)) × \(Int(selection.rect.height))",
        tr(tool.rawValue)))
    bar.update(
      tool, ink: selectedMark?.ink ?? ink, editor: editor, canScroll: !longImage,
      selected: selectedMark?.tool)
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
    var p = manualPosition ?? anchor
    if manualPosition == nil, !longImage, let window {
      let cursor = convert(window.mouseLocationOutsideOfEventStream, from: nil)
      let actual = CGPoint(x: max(safe.minX, min(p.x, safe.maxX - size.width)), y: p.y)
      if CGRect(origin: actual, size: size).insetBy(dx: -6, dy: -6).contains(cursor) {
        p.y = above >= safe.minY && above != p.y ? above : safe.minY
      }
    }
    toolbar.setFrameOrigin(
      CGPoint(
        x: max(safe.minX, min(p.x, safe.maxX - size.width)),
        y: max(safe.minY, min(p.y, safe.maxY - size.height))))
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    let space = self.space
    NSColor.black.setFill()
    bounds.fill()
    c.saveGState()
    if longImage { c.clip(to: pageBounds) }
    c.translateBy(x: space.viewport.minX, y: space.viewport.minY)
    c.scaleBy(x: space.scale, y: space.scale)
    Renderer.draw(frameImage.image, selection: picking ? nil : selection, draft: draft, on: c)
    c.restoreGState()

    if picking {
      if let p = samplePoint,
        let value = try? ColorSampler.value(
          frameImage.image, at: space.pixel(p), format: colorFormat)
      {
        let box = PixelLoupe.frame(at: p, in: safeArea.insetBy(dx: 0, dy: 34))
        PixelLoupe.draw(image: frameImage.image, at: space.pixel(p), frame: box, on: c)
        label(
          value + "   ·   " + tr("右键选格式"), x: box.minX,
          y: box.minY > p.y ? box.maxY + 4 : box.minY - 30)
      } else {
        label(tr("点击取色，右键选格式，Esc 取消"), x: nil, y: safeArea.minY + 24)
      }
      return
    }
    let mask = NSBezierPath(rect: bounds)
    mask.windingRule = .evenOdd
    if let region = selection ?? hoverRegion { mask.appendRect(space.viewRect(region.rect)) }
    NSColor.black.withAlphaComponent(0.45).setFill()
    mask.fill()
    if case .select = gesture, let point = samplePoint {
      PixelLoupe.draw(
        image: frameImage.image, at: space.pixel(point),
        frame: PixelLoupe.frame(at: point, in: safeArea), on: c)
    }
    guard let selection else {
      if let hoverRegion {
        NSColor.controlAccentColor.setStroke()
        let path = NSBezierPath(rect: space.viewRect(hoverRegion.rect).insetBy(dx: 1, dy: 1))
        path.lineWidth = 2
        path.stroke()
      }
      let ocr = purpose == .ocr || operation == .recognizing
      let hint =
        purpose == .scroll
        ? tr("框选滚动内容，避开固定栏   ·   Esc 取消")
        : ocr
          ? tr("松手复制文字   ·   按住 ⌥ 松手先编辑   ·   Esc 取消")
          : quickCopy ? tr("点击窗口或拖动框选   ·   按住 ⌥ 松手编辑") : tr("点击窗口或拖动框选   ·   右键或 Esc 取消")
      label(hint, x: nil, y: safeArea.minY + 26)
      return
    }
    let r = space.viewRect(selection.rect)
    c.saveGState()
    if longImage { c.clip(to: pageBounds.insetBy(dx: -5, dy: -5)) }
    NSColor.white.setStroke()
    NSBezierPath(rect: r).stroke()
    if textDoesNotFit, let field = typing {
      c.restoreGState()
      let below = field.frame.maxY + 6
      let above = field.frame.minY - Self.labelHeight - 6
      label(
        textFitHint, x: field.frame.minX,
        y: below + Self.labelHeight <= safeArea.maxY ? below : above)
      return
    }
    guard !hiddenTools, textRegions == nil else {
      c.restoreGState()
      return
    }
    NSColor.white.setFill()
    for handle in Handle.allCases {
      let p = handle.point(in: r)
      NSBezierPath(
        roundedRect: NSRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8), xRadius: 2, yRadius: 2
      ).fill()
    }
    if let mark = selectedMark, typing == nil {
      let box = space.viewRect(mark.bounds).insetBy(dx: -3, dy: -3)
      let outline = NSBezierPath(rect: box)
      outline.setLineDash([4, 2], count: 2, phase: 0)
      NSColor.controlAccentColor.setStroke()
      outline.stroke()
      for (_, point) in mark.grips {
        let p = space.viewRect(CGRect(origin: point, size: .zero)).origin
        let handle = NSBezierPath(ovalIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
        handle.fill()
        handle.lineWidth = 2
        handle.stroke()
      }
    }
    c.restoreGState()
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
      y: above < safeArea.minY || overlap
        ? (r.maxY + 34 <= safeArea.maxY && (toolbar.isHidden || toolbar.frame.minY > r.maxY + 34)
          ? r.maxY + 8 : r.minY + 12) : above)
  }

  private static let labelHeight: CGFloat = 26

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
    guard !busy, gesture == nil else { return }
    let point = convert(event.locationInWindow, from: nil)
    if picking {
      if let keyboardOrigin, hypot(point.x - keyboardOrigin.x, point.y - keyboardOrigin.y) < 2 {
        return
      }
      keyboardOrigin = nil
      samplePoint = point
      if window?.isKeyWindow == false { window?.makeKey() }
      needsDisplay = true
    } else if purpose == .capture && editor.selection == nil {
      let next = frameImage.window(at: space.pixel(point))
      if next != hoverRegion {
        hoverRegion = next
        needsDisplay = true
      }
    }
  }

  private func copyColor(at pixel: CGPoint) {
    do { onColor(try ColorSampler.value(frameImage.image, at: pixel, format: colorFormat)) } catch {
      showError(error, title: tr("取色失败"))
    }
  }

  @objc private func changeFormat(_ sender: NSMenuItem) {
    if let value = ColorFormat(rawValue: sender.title) { colorFormat = value }
  }

  private func colorKey(_ event: NSEvent) {
    guard let window else { return }
    let cursor = convert(window.mouseLocationOutsideOfEventStream, from: nil)
    var pixel = space.pixel(samplePoint ?? cursor)
    switch Int(event.keyCode) {
    case kVK_Return, kVK_ANSI_KeypadEnter:
      if !event.isARepeat { copyColor(at: pixel) }
      return
    case kVK_LeftArrow: pixel.x -= 1
    case kVK_RightArrow: pixel.x += 1
    case kVK_UpArrow: pixel.y -= 1
    case kVK_DownArrow: pixel.y += 1
    default: return
    }
    keyboardOrigin = cursor
    pixel.x = max(0, min(imageSize.width - 1, floor(pixel.x))) + 0.5
    pixel.y = max(0, min(imageSize.height - 1, floor(pixel.y))) + 0.5
    samplePoint = space.viewRect(CGRect(origin: pixel, size: .zero)).origin
    setAccessibilityValue(try? ColorSampler.value(frameImage.image, at: pixel, format: colorFormat))
    NSAccessibility.post(element: self, notification: .valueChanged)
    needsDisplay = true
  }

  override func mouseDown(with event: NSEvent) {
    guard !busy, commitText() else { return }
    if window?.isKeyWindow == false { window?.makeKey() }
    window?.makeFirstResponder(self)
    let point = convert(event.locationInWindow, from: nil)
    guard space.viewport.contains(point), !longImage || pageBounds.contains(point) else { return }
    origin = space.pixel(point)
    if picking {
      copyColor(at: keyboardOrigin == nil ? origin : samplePoint.map(space.pixel) ?? origin)
      return
    }
    hoverRegion = nil
    preview = editor.selection
    if let previous = editor.selection {
      let r = space.viewRect(previous.rect)
      let grip = selectedMark?.grips.first { _, p in
        hypot(p.x - origin.x, p.y - origin.y) <= 8 / space.scale
      }
      if holdingSpace {
        selectedIndex = nil
        gesture = .move
      } else if !hiddenTools, let selectedIndex, let grip {
        gesture = .edit(selectedIndex, grip.0)
      } else if tool == .move, let i = previous.annotation(at: origin, tolerance: 5 / space.scale) {
        selectedIndex = i
        if event.clickCount == 2, selectedMark?.tool == .text {
          editText()
          return
        }
        gesture = .edit(i, nil)
      } else if !hiddenTools, let handle = Handle.hit(point, in: r) {
        selectedIndex = nil
        gesture = .resize(handle)
      } else if !r.contains(point) {
        selectedIndex = nil
        guard previous.marks.isEmpty else {
          invalidate()
          return
        }
        gesture = .select
      } else if tool == .move {
        selectedIndex = nil
        if event.clickCount == 2 && previous.marks.isEmpty {
          output(.copy)
          return
        }
        gesture = .move
      } else if tool == .text {
        startText(at: point, selection: r)
        return
      } else if tool == .number {
        var next = previous
        let number =
          1 + (previous.marks.filter { $0.tool == .number }.compactMap { Int($0.text) }.max() ?? 0)
        let size = min(28 / space.scale, previous.rect.width, previous.rect.height)
        let x = min(max(origin.x - size / 2, previous.rect.minX), previous.rect.maxX - size)
        let y = min(max(origin.y - size / 2, previous.rect.minY), previous.rect.maxY - size)
        next.add(
          Annotation(
            tool: tool, ink: ink, width: size,
            points: [CGPoint(x: x, y: y), CGPoint(x: x + size, y: y + size)], text: String(number)))
        editor.commit(next)
      } else {
        gesture = .draw
        draft = Annotation(
          tool: tool, ink: ink, width: (tool == .highlight ? 16 : 3) / space.scale, points: [origin]
        )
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
    case .select:
      samplePoint = convert(event.locationInWindow, from: nil)
      preview = Selection(ImageSpace.rectangle(origin, p))
    case .move:
      preview = editor.selection
      preview?.move(by: delta, within: imageSize)
    case .resize(let handle):
      if let old = editor.selection {
        preview?.rect = handle.resize(old.rect, by: delta, within: imageSize)
      }
    case .edit(let index, let grip):
      guard var current = editor.selection else { return }
      var mark = current.marks[index]
      mark.drag(grip, by: delta, in: current.rect)
      current.replace(index, with: mark)
      preview = current
    case .draw:
      if tool == .pencil || tool == .highlight {
        draft?.points.append(p)
      } else {
        draft?.points = [origin, p]
      }
    }
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    guard let gesture else { return }
    mouseDragged(with: event)
    defer { cancelGesture() }
    if case .select = gesture, purpose == .capture, editor.selection == nil, let point = samplePoint
    {
      let end = space.pixel(point)
      if hypot(end.x - origin.x, end.y - origin.y) * space.scale < 3 {
        preview = frameImage.window(at: origin)
      }
    }
    guard var next = preview else { return }
    if let draft, let last = draft.points.last {
      guard hypot(last.x - origin.x, last.y - origin.y) >= 1 || draft.points.count > 3 else {
        return
      }
      next.add(draft)
    }
    editor.commit(next)
    if case .select = gesture { confirmRegion(event) }
  }

  private func confirmRegion(_ event: NSEvent) {
    tool = .move
    manualPosition = nil
    hiddenTools = false
    hoverRegion = nil
    window?.acceptsMouseMovedEvents = false
    keepEditing = event.modifierFlags.contains(.option)
    onSelection()
  }

  private func cancelGesture() {
    gesture = nil
    draft = nil
    preview = nil
    invalidate()
  }

  private func editText() {
    guard let mark = selectedMark, mark.tool == .text, let selection else { return }
    startText(at: space.viewRect(mark.bounds).origin, selection: space.viewRect(selection.rect))
  }

  private func startText(at point: CGPoint, selection r: CGRect) {
    anchor = space.pixel(point)
    let w = min(300, max(120, r.width - 8))
    let field = NSTextField(
      frame: NSRect(
        x: max(4, min(point.x, bounds.maxX - w - 4, r.maxX - w)),
        y: max(safeArea.minY, min(point.y, r.maxY - 30)), width: w, height: 28))
    field.stringValue = selectedMark?.text ?? ""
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

  func controlTextDidChange(_ notification: Notification) {
    if textDoesNotFit { textDoesNotFit = false }
  }

  func commitText() -> Bool {
    guard let field = typing, var current = editor.selection else { return true }
    guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return false }
    let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.isEmpty {
      guard
        let mark = TextLayout.annotation(
          text, at: anchor, in: current.rect, scale: space.scale,
          ink: selectedMark?.ink ?? ink, fontSize: selectedMark?.width)
      else {
        if field.currentEditor() == nil { window?.makeFirstResponder(field) }
        textDoesNotFit = true
        NSAccessibility.post(
          element: field, notification: .announcementRequested,
          userInfo: [
            .announcement: textFitHint, .priority: NSAccessibilityPriorityLevel.high.rawValue,
          ])
        return false
      }
      if let selectedIndex { current.replace(selectedIndex, with: mark) } else { current.add(mark) }
      editor.commit(current)
    }
    endText()
    return true
  }

  private func endText() {
    textDoesNotFit = false
    typing?.removeFromSuperview()
    typing = nil
    window?.makeFirstResponder(self)
    invalidate()
  }

  private func perform(_ command: CaptureBar.Command) {
    guard !busy else { return }
    window?.makeFirstResponder(self)
    switch command {
    case .tool(let next):
      selectedIndex = nil
      tool = next
    case .ink(let next):
      if let selectedIndex, var current = editor.selection {
        var mark = current.marks[selectedIndex]
        mark.ink = next
        current.replace(selectedIndex, with: mark)
        editor.commit(current)
      } else {
        ink = next
      }
    case .size(let value):
      guard let selectedIndex, var current = editor.selection else { return }
      var mark = current.marks[selectedIndex]
      if mark.tool == .text {
        guard
          let resized = TextLayout.annotation(
            mark.text, at: mark.bounds.origin, in: current.rect, scale: space.scale, ink: mark.ink,
            fontSize: value / space.scale)
        else {
          NSSound.beep()
          return
        }
        mark = resized
      } else {
        mark.width = value / space.scale
      }
      current.replace(selectedIndex, with: mark)
      editor.commit(current)
    case .delete:
      guard let i = selectedIndex, var current = editor.selection else { return }
      selectedIndex = nil
      current.remove(i)
      editor.commit(current)
    case .editText: editText()
    case .undo:
      selectedIndex = nil
      editor.undo()
    case .redo:
      selectedIndex = nil
      editor.redo()
    case .save:
      output(NSApp.currentEvent?.modifierFlags.contains(.option) == true ? .quickSave : .save)
    case .ocr: recognizeSelection()
    case .editOCR: recognizeSelection(edit: true)
    case .selectOCR:
      if commitText(), let selection = editor.selection { onSelectOCR(selection) }
    case .scroll: if !longImage && commitText() { onScroll() }
    case .pin: output(.pin)
    case .copy: output(.copy)
    case .cancel: onCancel()
    }
    invalidate()
  }

  func recognizeSelection(edit: Bool = false) {
    guard !busy, commitText(), let selection = editor.selection else { return }
    if edit { onEditOCR(selection) } else { onOCR(selection) }
  }

  func output(_ destination: CaptureController.Destination) {
    guard !busy, commitText(), let selection = editor.selection else { return }
    onOutput(selection, destination)
  }

  override func cancelOperation(_ sender: Any?) {
    if textRegions != nil {
      endPickingText()
    } else if picking {
      onColor(nil)
    } else if busy {
      onCancel()
    } else if typing != nil {
      endText()
    } else if gesture != nil {
      cancelGesture()
    } else {
      onCancel()
    }
  }
  override func rightMouseDown(with event: NSEvent) {
    if picking {
      let menu = NSMenu()
      for format in ColorFormat.allCases {
        let item = menu.addItem(
          withTitle: format.rawValue, action: #selector(changeFormat(_:)), keyEquivalent: "")
        item.target = self
        item.state = format == colorFormat ? .on : .off
      }
      NSMenu.popUpContextMenu(menu, with: event, for: self)
      keyboardOrigin = nil
      if let window { samplePoint = convert(window.mouseLocationOutsideOfEventStream, from: nil) }
      needsDisplay = true
      return
    }
    if hiddenTools && canEdit {
      onVisibility()
    } else if canEdit, let selection,
      let i = selection.annotation(
        at: space.pixel(convert(event.locationInWindow, from: nil)), tolerance: 5 / space.scale)
    {
      tool = .move
      selectedIndex = i
      invalidate()
      layoutSubtreeIfNeeded()
      NSMenu.popUpContextMenu(bar.editMenu(for: selection.marks[i].tool), with: event, for: self)
    } else {
      cancelOperation(nil)
    }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if let textRegions { return textRegions.performKeyEquivalent(with: event) }
    if event.keyCode == kVK_Return
      && event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
      !picking, editor.selection != nil, gesture == nil
    {
      if !event.isARepeat { output(.copy) }
      return true
    }
    if typing != nil { return window?.handleEditingKey(event) == true }
    guard canEdit, editor.selection != nil else { return false }
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    switch (event.keyCode, flags) {
    case (UInt16(kVK_ANSI_Z), .command): perform(.undo)
    case (UInt16(kVK_ANSI_Z), [.command, .shift]): perform(.redo)
    case (UInt16(kVK_ANSI_C), .command): perform(.copy)
    case (UInt16(kVK_ANSI_S), .command): perform(.save)
    case (UInt16(kVK_ANSI_S), [.command, .shift]): output(.quickSave)
    default: return false
    }
    return true
  }

  override func keyDown(with event: NSEvent) {
    if textRegions != nil { return }
    if event.keyCode == kVK_Escape {
      cancelOperation(nil)
      return
    }
    if picking {
      colorKey(event)
      return
    }
    if canEdit, purpose == .capture, editor.selection == nil,
      event.modifierFlags.intersection([.command, .control]).isEmpty
    {
      if event.keyCode == kVK_Tab {
        let windows = frameImage.windows
        guard !windows.isEmpty else { return }
        let back = event.modifierFlags.contains(.shift)
        let current = hoverRegion.flatMap { windows.firstIndex(of: $0.rect) }
        let index = ((current ?? (back ? 0 : -1)) + (back ? -1 : 1) + windows.count) % windows.count
        let r = windows[index]
        hoverRegion = Selection(r)
        setAccessibilityValue(tr("窗口 %d，%d × %d 像素", index + 1, Int(r.width), Int(r.height)))
        NSAccessibility.post(element: self, notification: .valueChanged)
        needsDisplay = true
        return
      }
      if let hoverRegion, !event.isARepeat,
        event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter
      {
        restoreRegion(hoverRegion)
        confirmRegion(event)
        return
      }
    }
    guard canEdit,
      event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
      var current = editor.selection
    else { return }
    if longImage, !event.modifierFlags.contains(.shift) {
      switch Int(event.keyCode) {
      case kVK_Home:
        scrollPage(to: 0)
        return
      case kVK_End:
        scrollPage(to: space.viewport.height)
        return
      case kVK_PageUp:
        scrollPage(to: scrollOffset - pageBounds.height)
        return
      case kVK_PageDown:
        scrollPage(to: scrollOffset + pageBounds.height)
        return
      default: break
      }
    }
    var d = CGPoint.zero
    switch Int(event.keyCode) {
    case kVK_Return, kVK_ANSI_KeypadEnter:
      if !event.isARepeat { output(.copy) }
      return
    case kVK_Tab:
      if !hiddenTools { window?.makeFirstResponder(bar) }
      return
    case kVK_Delete, kVK_ForwardDelete:
      if !event.isARepeat { perform(.delete) }
      return
    case kVK_ANSI_O:
      if !event.isARepeat { recognizeSelection(edit: event.modifierFlags.contains(.shift)) }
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
    if let selectedIndex {
      var mark = current.marks[selectedIndex]
      mark.drag(nil, by: d, in: current.rect)
      current.replace(selectedIndex, with: mark)
    } else if event.modifierFlags.contains(.shift) {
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
