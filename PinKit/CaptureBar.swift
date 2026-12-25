import AppKit
import Carbon.HIToolbox

private final class ToolButton: NSButton {
  override var allowsVibrancy: Bool { false }
  private let primary: Bool
  private let labelKey: String
  var selected = false { didSet { if selected != oldValue { style() } } }
  private var hovering = false
  let perform: () -> Void

  init(_ symbol: String, title: String, primary: Bool = false, perform: @escaping () -> Void) {
    labelKey = title
    self.primary = primary
    self.perform = perform
    super.init(frame: NSRect(x: 0, y: 0, width: primary ? 74 : 34, height: 34))
    isBordered = false
    bezelStyle = .regularSquare
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    imagePosition = primary ? .imageLeading : .imageOnly
    imageHugsTitle = true
    refreshLanguage()
    target = self
    action = #selector(pressed)
    wantsLayer = true
    layer?.cornerRadius = 16
    layer?.cornerCurve = .continuous
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    style()
  }

  required init?(coder: NSCoder) { nil }
  func refreshLanguage() {
    self.title = primary ? tr("复制") : ""
    if primary {
      attributedTitle = NSAttributedString(
        string: tr("复制"),
        attributes: [
          .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        ])
    }
    toolTip = tr(labelKey)
    image?.accessibilityDescription = toolTip
    setAccessibilityLabel(toolTip)
  }
  @objc private func pressed() { perform() }
  override func mouseEntered(with event: NSEvent) {
    hovering = true
    style()
  }
  override func mouseExited(with event: NSEvent) {
    hovering = false
    style()
  }

  private func style() {
    let fill: NSColor
    if primary || selected {
      fill = NSColor(
        srgbRed: 0.03, green: hovering ? 0.33 : 0.40, blue: hovering ? 0.74 : 0.86, alpha: 1)
    } else {
      fill = NSColor.labelColor.withAlphaComponent(hovering && isEnabled ? 0.14 : 0)
    }
    layer?.backgroundColor = fill.cgColor
    layer?.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
    layer?.borderWidth = selected ? 1.5 : 0
    let foreground: NSColor =
      primary || selected || effectiveAppearance.darkControls ? .white : .black
    contentTintColor = foreground
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    style()
  }
}

extension Ink {
  fileprivate var name: String {
    switch self {
    case .red: tr("红色")
    case .yellow: tr("黄色")
    case .green: tr("绿色")
    case .blue: tr("蓝色")
    case .white: tr("白色")
    case .black: tr("墨色")
    }
  }

  fileprivate var swatchImage: NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
      let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
      NSColor(cgColor: color)?.setFill()
      circle.fill()
      (self == .black ? NSColor.white : .black).withAlphaComponent(0.55).setStroke()
      circle.stroke()
      return true
    }
    image.accessibilityDescription = name
    return image
  }
}

final class CaptureBar: NSView {
  enum Command {
    case tool(Tool)
    case ink(Ink)
    case undo, redo, ocr, scroll, pin, save, copy, cancel
  }

  var moreMenu: () -> NSMenu? = { nil }
  var send: (Command) -> Void = { _ in }
  var move: (CGPoint?) -> Void = { _ in }
  private var start: NSPoint?
  private var initial = NSPoint.zero
  private var didMove = false
  private var tools: [Tool: ToolButton] = [:]
  private var scrollButton: ToolButton!
  private var undoButton: ToolButton!
  private var redoButton: ToolButton!
  private var moreButton: ToolButton!
  private var swatch: ToolButton!
  private var color: Ink = .red {
    didSet {
      guard color != oldValue else { return }
      updateSwatch()
    }
  }
  private var nextX: CGFloat = 28
  private var original: [NSRect] = []
  private var wrapped = false

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 46))
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshLanguage), name: LanguageSettings.changed, object: nil)
    focusRingType = .exterior
    for tool in Tool.allCases {
      tools[tool] = add(tool.symbol, tool.rawValue, .tool(tool))
    }
    swatch = ToolButton("circle.fill", title: "标注颜色") { [weak self] in self?.chooseInk() }
    place(swatch)
    divide()
    undoButton = add("arrow.uturn.backward", "撤销 ⌘Z", .undo)
    redoButton = add("arrow.uturn.forward", "重做 ⇧⌘Z", .redo)
    divide()
    scrollButton = add("arrow.up.and.down.square", "滚动截图", .scroll)
    add("text.viewfinder", "识别选区文字并复制", .ocr)
    add("pin", "贴出选区 P", .pin)
    add("square.and.arrow.down", "保存 PNG ⌘S", .save)
    moreButton = ToolButton("ellipsis", title: "更多操作") { [weak self] in self?.showMore() }
    place(moreButton)
    add("xmark", "取消截图", .cancel)
    nextX += 6
    add("doc.on.doc", "复制截图 ⌘C", .copy, primary: true)
    refreshLanguage()
    original = subviews.map(\.frame)
    setFrameSize(NSSize(width: nextX + 4, height: 46))
  }

  required init?(coder: NSCoder) { nil }

  @objc private func refreshLanguage() {
    toolTip = tr("拖动把手移动工具栏，单击复位")
    setAccessibilityLabel(tr("移动工具栏，方向键微调，空格复位"))
    for case let button as ToolButton in subviews { button.refreshLanguage() }
    updateSwatch()
  }

  func fit(width: CGFloat) {
    let compact = width < nextX + 4
    guard compact != wrapped else { return }
    wrapped = compact
    let split = swatch.frame.maxX
    var nextButton: CGFloat = 4
    for (view, originalFrame) in zip(subviews, original) {
      var rect = originalFrame
      view.isHidden = false
      if compact {
        if rect.minX <= split {
          rect.origin.y += 38
        } else if view is NSBox {
          view.isHidden = true
        } else {
          rect.origin.x = nextButton
          if rect.width == 34 { rect.size.width = 30 }
          nextButton += rect.width + 2
        }
      }
      view.frame = rect
    }
    setFrameSize(
      compact
        ? NSSize(width: max(split + 6, nextButton + 4), height: 84)
        : NSSize(width: nextX + 4, height: 46))
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.secondaryLabelColor.setFill()
    for x in [12, 17] {
      for y in [17, 23, 29] {
        NSBezierPath(ovalIn: NSRect(x: x, y: y + (wrapped ? 38 : 0), width: 2, height: 2)).fill()
      }
    }
  }

  @discardableResult private func add(
    _ icon: String, _ title: String, _ command: Command, primary: Bool = false
  ) -> ToolButton {
    let b = ToolButton(icon, title: title, primary: primary) { [weak self] in self?.send(command) }
    place(b)
    return b
  }

  private func place(_ button: ToolButton) {
    button.setFrameOrigin(NSPoint(x: nextX, y: 6))
    nextX += button.frame.width + 2
    addSubview(button)
  }

  private func divide() {
    let line = NSBox(frame: NSRect(x: nextX + 6, y: 12, width: 1, height: 22))
    line.boxType = .separator
    addSubview(line)
    nextX += 14
  }

  func update(_ tool: Tool, ink: Ink, editor: Editor, canScroll: Bool = true) {
    scrollButton.isEnabled = canScroll
    for (t, button) in tools {
      button.selected = tool == t
      button.setAccessibilityValue(tool == t ? 1 : 0)
    }
    color = ink
    undoButton.isEnabled = editor.canUndo
    redoButton.isEnabled = editor.canRedo
  }

  private func updateSwatch() {
    swatch.image = color.swatchImage
    swatch.setAccessibilityValue(color.name)
  }

  private func showMore() {
    moreMenu()?.popUp(
      positioning: nil, at: NSPoint(x: moreButton.frame.minX, y: moreButton.frame.minY), in: self)
  }

  private func chooseInk() {
    let menu = NSMenu()
    for ink in Ink.allCases {
      let item = menu.addItem(
        withTitle: ink.name, action: #selector(changeColor(_:)), keyEquivalent: "")
      item.target = self
      item.tag = ink.rawValue
      item.state = color == ink ? .on : .off
      item.image = ink.swatchImage
    }
    menu.popUp(positioning: nil, at: NSPoint(x: swatch.frame.minX, y: swatch.frame.minY), in: self)
  }

  @objc private func changeColor(_ sender: NSMenuItem) {
    if let ink = Ink(rawValue: sender.tag) { send(.ink(ink)) }
  }

  override var acceptsFirstResponder: Bool { true }
  override var focusRingMaskBounds: NSRect {
    NSRect(x: 6, y: wrapped ? 46 : 8, width: 17, height: 30)
  }

  override func drawFocusRingMask() {
    NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 6, yRadius: 6).fill()
  }

  override func keyDown(with event: NSEvent) {
    guard var origin = superview?.frame.origin,
      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
    else {
      super.keyDown(with: event)
      return
    }
    switch Int(event.keyCode) {
    case kVK_LeftArrow: origin.x -= 1
    case kVK_RightArrow: origin.x += 1
    case kVK_UpArrow: origin.y -= 1
    case kVK_DownArrow: origin.y += 1
    case kVK_Space, kVK_Return:
      move(nil)
      return
    case kVK_Escape:
      window?.makeFirstResponder(superview?.superview)
      return
    default:
      super.keyDown(with: event)
      return
    }
    move(origin)
  }

  override func mouseDown(with event: NSEvent) {
    start = event.locationInWindow
    initial = superview?.frame.origin ?? .zero
    didMove = false
  }
  override func mouseDragged(with event: NSEvent) {
    guard let start else { return }
    let dx = event.locationInWindow.x - start.x
    let dy = event.locationInWindow.y - start.y
    guard didMove || hypot(dx, dy) > 3 else { return }
    didMove = true
    move(NSPoint(x: initial.x + dx, y: initial.y - dy))
  }
  override func mouseUp(with event: NSEvent) {
    if !didMove && event.locationInWindow == start { move(nil) }
    start = nil
  }
}
