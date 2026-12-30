import AppKit
import Carbon.HIToolbox

@MainActor final class TextRegions: NSView {
  enum Action { case copy, finish, edit }
  private let regions: [TextRecognizer.Region]
  private let controls = NSView()
  private let back = NSButton()
  private let copyButton = NSButton()
  private let editButton = NSButton()
  private let hint = NSTextField(labelWithString: "")
  private lazy var surface = ToolbarSurface(controls: controls, radius: 18)
  var area: CGRect = .zero
  var clipArea: CGRect = .zero
  var onExit: () -> Void = {}
  var reveal: (CGRect) -> Void = { _ in }
  var deliver: (String, Action) -> Bool = { _, _ in false }
  private var anchor: Int?
  private var end: Int?
  private var dragging = false
  private var selected: ClosedRange<Int>? {
    guard let anchor, let end else { return nil }
    return min(anchor, end)...max(anchor, end)
  }
  var selectedText: String {
    guard let selected else { return "" }
    return regions[selected].map(\.text).joined(separator: "\n")
  }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  var reservedHeight: CGFloat { InteractionStyle.toolbarHeight + 24 }

  init(frame: CGRect, regions: [TextRecognizer.Region]) {
    precondition(!regions.isEmpty)
    self.regions = regions
    super.init(frame: frame)
    autoresizingMask = [.width, .height]
    back.action = #selector(leave)
    editButton.action = #selector(edit)
    copyButton.action = #selector(commit)
    copyButton.bezelColor = InteractionStyle.primary
    for button in [back, editButton, copyButton] {
      button.target = self
      button.bezelStyle = .rounded
      controls.addSubview(button)
    }
    controls.addSubview(hint)
    addSubview(surface)
    setAccessibilityElement(true)
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshLanguage), name: LanguageSettings.changed, object: nil)
    refreshLanguage()
    updateSelection()
  }
  required init?(coder: NSCoder) { nil }

  @objc private func refreshLanguage() {
    hint.stringValue = tr("点选或拖选文字")
    hint.sizeToFit()
    for (button, title, symbol) in [
      (back, tr("返回选区"), "chevron.backward"), (editButton, tr("编辑文字"), "square.and.pencil"),
      (copyButton, tr("复制选中"), "doc.on.doc"),
    ] {
      button.title = title
      button.toolTip = title
      button.setAccessibilityLabel(title)
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    }
    setAccessibilityLabel(tr("单击选行，拖动选多行，回车复制，Esc 返回"))
    superview?.needsLayout = true
  }

  func position(in space: CGRect) {
    if let selected, !selected.contains(where: visible) {
      anchor = nil
      end = nil
      updateSelection()
    }
    let buttons = [back, editButton, copyButton]
    let gap: CGFloat = 8
    var width = gap
    for button in buttons {
      button.imagePosition = button === editButton ? .imageOnly : .noImage
      button.sizeToFit()
      width += button.frame.width + gap
    }
    for button in buttons where width > space.width && button.imagePosition != .imageOnly {
      button.imagePosition = .imageOnly
      let compact = min(InteractionStyle.toolbarHeight, button.frame.width)
      width -= button.frame.width - compact
      button.setFrameSize(NSSize(width: compact, height: button.frame.height))
    }
    width = min(
      space.width, max(width, back.frame.width + hint.intrinsicContentSize.width + 3 * gap))
    let height = reservedHeight - 12
    surface.frame = CGRect(
      x: space.midX - width / 2, y: space.maxY - height, width: width, height: height)
    var x = gap
    for button in buttons {
      button.setFrameOrigin(CGPoint(x: x, y: (height - button.frame.height) / 2))
      x += button.frame.width + gap
    }
    hint.frame = CGRect(
      x: back.frame.maxX + gap, y: (height - hint.frame.height) / 2,
      width: max(0, width - back.frame.maxX - 2 * gap), height: hint.frame.height)
    hint.lineBreakMode = .byTruncatingTail
    needsDisplay = true
  }

  private func visible(_ i: Int) -> Bool {
    let rect = regions[i].frame(in: area)
    return clipArea.contains(CGPoint(x: rect.midX, y: rect.midY))
  }

  override func draw(_ dirtyRect: NSRect) {
    clipArea.clip()
    for (i, line) in regions.enumerated() {
      let rect = line.frame(in: area).insetBy(dx: -2, dy: -1)
      guard dirtyRect.intersects(rect) else { continue }
      let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
      let active = selected?.contains(i) == true
      NSColor.systemBlue.withAlphaComponent(active ? 0.34 : 0.09).setFill()
      path.fill()
      NSColor.systemBlue.withAlphaComponent(active ? 1 : 0.5).setStroke()
      path.stroke()
    }
  }

  private func hit(_ event: NSEvent) -> Int? {
    let point = convert(event.locationInWindow, from: nil)
    guard clipArea.contains(point) else { return nil }
    return regions.firstIndex { $0.frame(in: area).insetBy(dx: -2, dy: -2).contains(point) }
  }

  private func updateSelection() {
    hint.isHidden = selected != nil
    editButton.isHidden = selected == nil
    copyButton.isHidden = selected == nil
    editButton.isEnabled = selected != nil
    copyButton.isEnabled = selected != nil
    needsDisplay = true
    setAccessibilityValue(selectedText)
    NSAccessibility.post(element: self, notification: .valueChanged)
  }
  private func select(_ index: Int, extend: Bool) {
    end = index
    if !extend || anchor == nil { anchor = index }
    updateSelection()
  }
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    let index = hit(event)
    dragging = index != nil
    if let index {
      select(index, extend: event.modifierFlags.contains(.shift))
    } else {
      anchor = nil
      end = nil
      updateSelection()
    }
  }
  override func mouseDragged(with event: NSEvent) {
    if dragging, let i = hit(event) { select(i, extend: true) }
  }
  override func mouseUp(with event: NSEvent) { dragging = false }
  override func scrollWheel(with event: NSEvent) { superview?.scrollWheel(with: event) }
  @objc private func leave() { onExit() }
  @objc private func commit() { submit(.finish) }
  @objc private func edit() { submit(.edit) }
  private func submit(_ action: Action) {
    superview?.layoutSubtreeIfNeeded()
    guard let selected, selected.contains(where: visible) else { return }
    if deliver(selectedText, action), action == .finish { onExit() }
  }
  override func cancelOperation(_ sender: Any?) { leave() }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if flags == .command && event.keyCode == kVK_ANSI_C {
      if !event.isARepeat { submit(.copy) }
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
  override func keyDown(with event: NSEvent) {
    switch Int(event.keyCode) {
    case kVK_Escape: if !event.isARepeat { leave() }
    case kVK_Return, kVK_ANSI_KeypadEnter: if !event.isARepeat { commit() }
    case kVK_UpArrow, kVK_DownArrow:
      superview?.layoutSubtreeIfNeeded()
      let down = event.keyCode == kVK_DownArrow
      let index: Int?
      if let end {
        index = end + (down ? 1 : -1)
      } else {
        index = down ? regions.indices.first(where: visible) : regions.indices.last(where: visible)
      }
      guard let index, regions.indices.contains(index) else { return }
      select(index, extend: event.modifierFlags.contains(.shift))
      reveal(regions[index].frame(in: area))
    default: super.keyDown(with: event)
    }
  }
}
