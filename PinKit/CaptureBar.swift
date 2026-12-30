import AppKit
import Carbon.HIToolbox

private final class ToolButton: NSButton {
  override var allowsVibrancy: Bool { false }
  private let primary: Bool
  private let labelKey: String
  private let caption: String?
  var preferredWidth: CGFloat { caption == nil ? 34 : 110 }
  var compact = false { didSet { refreshLanguage() } }
  var selected = false { didSet { if selected != oldValue { style() } } }
  private var hovering = false
  let perform: () -> Void

  init(
    _ symbol: String, title: String, primary: Bool = false, caption: String? = nil,
    perform: @escaping () -> Void
  ) {
    labelKey = title
    self.primary = primary
    self.caption = caption
    self.perform = perform
    super.init(frame: NSRect(x: 0, y: 0, width: caption != nil ? 112 : 34, height: 34))
    isBordered = false
    bezelStyle = .regularSquare
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    imagePosition = caption != nil ? .imageLeading : .imageOnly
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
    let label = caption.map { tr($0) } ?? ""
    self.title = label
    if primary {
      attributedTitle = NSAttributedString(
        string: label,
        attributes: [
          .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        ])
    }
    // AppKit changes the image position when assigning a title.
    imagePosition = compact || label.isEmpty ? .imageOnly : .imageLeading
    toolTip = tr(labelKey)
    image?.accessibilityDescription = toolTip
    setAccessibilityLabel(toolTip)
  }
  override var acceptsFirstResponder: Bool { isEnabled }
  override func keyDown(with event: NSEvent) {
    if let bar = superview as? CaptureBar, bar.navigate(event, from: self) { return }
    if [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space].contains(Int(event.keyCode)),
      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
    {
      if !event.isARepeat { performClick(nil) }
      return
    }
    super.keyDown(with: event)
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
    if primary {
      fill = hovering ? InteractionStyle.pressed : InteractionStyle.primary
    } else if selected {
      fill = InteractionStyle.selection
    } else {
      fill = NSColor.labelColor.withAlphaComponent(hovering && isEnabled ? 0.14 : 0)
    }
    layer?.backgroundColor = fill.cgColor
    layer?.borderColor = NSColor.systemBlue.withAlphaComponent(0.8).cgColor
    layer?.borderWidth = selected ? 1.5 : 0
    let foreground: NSColor =
      primary || effectiveAppearance.darkControls ? .white : .black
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
    case size(CGFloat)
    case delete, editText
    case undo, redo, ocr, editOCR, selectOCR, scroll, pin, save, copy, cancel
  }

  var moreMenu: () -> NSMenu? = { nil }
  var send: (Command) -> Void = { _ in }
  var move: (CGPoint?) -> Void = { _ in }
  private var start: NSPoint?
  private var initial = NSPoint.zero
  private var didMove = false
  private var currentTool: Tool = .move
  private var selectedTool: Tool?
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
  var onResize: () -> Void = {}
  private var markupButton: ToolButton!
  private var markup: [ToolButton] = []
  private var actions: [ToolButton] = []
  private var expanded = false
  private var lastWidth: CGFloat = 0

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 46))
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshLanguage), name: LanguageSettings.changed, object: nil)
    setAccessibilityElement(true)
    setAccessibilityRole(.toolbar)
    focusRingType = .exterior
    markupButton = ToolButton("pencil.tip", title: "标注", caption: "标注") { [weak self] in
      self?.toggleMarkup()
    }
    place(markupButton)
    for tool in Tool.allCases where !Tool.additional.contains(tool) {
      tools[tool] = add(tool.symbol, tool.rawValue, .tool(tool))
    }
    swatch = ToolButton("circle.fill", title: "标注颜色") { [weak self] in self?.chooseInk() }
    place(swatch)
    undoButton = add("arrow.uturn.backward", "撤销 ⌘Z", .undo)
    redoButton = add("arrow.uturn.forward", "重做 ⇧⌘Z", .redo)
    markup = Array(actions.dropFirst())
    actions = [markupButton]
    scrollButton = add("arrow.up.and.down.square", "滚动截图", .scroll)
    add("pin", "贴出选区 P", .pin)
    moreButton = ToolButton("ellipsis", title: "更多操作") { [weak self] in self?.showMore() }
    place(moreButton)
    add("xmark", "取消截图", .cancel)
    add("text.viewfinder", "复制文字 O", .ocr, caption: "复制文字")
    add("doc.on.doc", "复制图片 ⌘C", .copy, primary: true, caption: "复制图片")
    refreshLanguage()
    fit(width: .greatestFiniteMagnitude)
  }

  required init?(coder: NSCoder) { nil }

  @objc private func refreshLanguage() {
    toolTip = tr("拖动把手移动工具栏，单击复位")
    setAccessibilityLabel(tr("移动工具栏，方向键微调，空格复位"))
    for case let button as ToolButton in subviews { button.refreshLanguage() }
    updateSwatch()
  }

  private func toggleMarkup() {
    expanded.toggle()
    if !expanded { send(.tool(.move)) }
    relayout()
    onResize()
  }

  private func relayout() {
    let width = lastWidth
    lastWidth = 0
    fit(width: width)
  }

  func fit(width: CGFloat) {
    guard width > 0, width != lastWidth else { return }
    lastWidth = width
    let inset: CGFloat = 28
    let available = width - inset - 6
    func arrange(_ row: [ToolButton], y: CGFloat) -> CGFloat {
      let step = min(36, floor(available / CGFloat(row.count)))
      // Spend spare width on the output labels first, starting with Copy Image.
      var spare = available - step * CGFloat(row.count)
      for button in row.reversed() {
        let extra = max(0, button.preferredWidth + 2 - step)
        button.compact = extra > spare
        if !button.compact { spare -= extra }
      }
      var x = inset
      for button in row {
        let size = button.compact ? max(1, step - 2) : button.preferredWidth
        button.frame = CGRect(x: x, y: y, width: size, height: InteractionStyle.toolbarHeight)
        x += size + 2
      }
      return x + 6
    }
    let width1 = arrange(actions, y: 6)
    let width2 = arrange(markup, y: 44)
    for button in markup { button.isHidden = !expanded }
    markupButton.selected = expanded
    markupButton.setAccessibilityValue(expanded ? 1 : 0)
    setFrameSize(NSSize(width: expanded ? max(width1, width2) : width1, height: expanded ? 84 : 46))
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.secondaryLabelColor.setFill()
    for x in [12, 17] {
      for y in [17, 23, 29] {
        NSBezierPath(ovalIn: NSRect(x: x, y: y + (expanded ? 38 : 0), width: 2, height: 2)).fill()
      }
    }
  }

  @discardableResult private func add(
    _ icon: String, _ title: String, _ command: Command, primary: Bool = false,
    caption: String? = nil
  ) -> ToolButton {
    let b = ToolButton(icon, title: title, primary: primary, caption: caption) { [weak self] in
      self?.send(command)
    }
    place(b)
    return b
  }

  private func place(_ button: ToolButton) {
    actions.append(button)
    addSubview(button)
  }

  func update(_ tool: Tool, ink: Ink, editor: Editor, canScroll: Bool = true, selected: Tool? = nil)
  {
    if !expanded && (tool != .move || selected != nil) {
      expanded = true
      relayout()
    }
    currentTool = tool
    selectedTool = selected
    let extra = Tool.additional.contains(tool)
    moreButton.selected = extra
    moreButton.setAccessibilityValue(extra ? 1 : 0)
    let title = extra ? tr(tool.rawValue) : tr("更多操作")
    moreButton.image = NSImage(
      systemSymbolName: extra ? tool.symbol : "ellipsis", accessibilityDescription: title)
    moreButton.toolTip = title
    moreButton.setAccessibilityLabel(title)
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
    makeMoreMenu().popUp(
      positioning: nil, at: NSPoint(x: moreButton.frame.minX, y: moreButton.frame.minY), in: self)
  }

  func makeMoreMenu() -> NSMenu {
    let menu = moreMenu() ?? NSMenu()
    if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
    for tool in Tool.additional.reversed() {
      let item = menu.insertItem(
        withTitle: tr(tool.rawValue), action: #selector(changeTool(_:)), keyEquivalent: "", at: 0)
      item.target = self
      item.representedObject = tool
      item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil)
      item.state = currentTool == tool ? .on : .off
    }
    if let selectedTool {
      let item = menu.insertItem(withTitle: tr("编辑标注"), action: nil, keyEquivalent: "", at: 0)
      item.submenu = editMenu(for: selectedTool)
    }
    menu.insertItem(.separator(), at: 0)
    for (title, symbol, command) in [
      (tr("保存 PNG…"), "square.and.arrow.down", Command.save),
      (tr("在图上选字"), "text.cursor", .selectOCR),
      (tr("编辑文字…"), "square.and.pencil", .editOCR),
    ] {
      let item = menu.insertItem(
        withTitle: title, action: #selector(runCommand(_:)), keyEquivalent: "", at: 0)
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      item.target = self
      item.representedObject = command
    }
    return menu
  }

  @objc private func runCommand(_ item: NSMenuItem) {
    if let command = item.representedObject as? Command { send(command) }
  }

  @objc private func changeTool(_ sender: NSMenuItem) {
    if let tool = sender.representedObject as? Tool { send(.tool(tool)) }
  }

  func editMenu(for tool: Tool) -> NSMenu {
    let menu = NSMenu()
    if tool == .text {
      menu.addItem(withTitle: tr("编辑文字"), action: #selector(editText), keyEquivalent: "").target =
        self
    }
    if tool != .mosaic {
      menu.addItem(withTitle: tr("标注颜色"), action: nil, keyEquivalent: "").submenu = inkMenu()
    }
    if ![Tool.solid, .number].contains(tool) {
      let sizes = NSMenu()
      let values =
        tool == .text
        ? [12, 16, 18, 24, 32, 48] : tool == .highlight ? [8, 16, 24, 32] : [1, 2, 3, 5, 8, 12]
      for value in values {
        let item = sizes.addItem(
          withTitle: String(value), action: #selector(changeSize(_:)), keyEquivalent: "")
        item.tag = value
        item.target = self
      }
      menu.addItem(withTitle: tool == .text ? tr("字号") : tr("粗细"), action: nil, keyEquivalent: "")
        .submenu = sizes
    }
    menu.addItem(.separator())
    menu.addItem(withTitle: tr("删除标注"), action: #selector(deleteMark), keyEquivalent: "").target =
      self
    return menu
  }

  @objc private func changeSize(_ sender: NSMenuItem) { send(.size(CGFloat(sender.tag))) }
  @objc private func deleteMark() { send(.delete) }
  @objc private func editText() { send(.editText) }

  private func inkMenu() -> NSMenu {
    let menu = NSMenu()
    for ink in Ink.allCases {
      let item = menu.addItem(
        withTitle: ink.name, action: #selector(changeColor(_:)), keyEquivalent: "")
      item.target = self
      item.tag = ink.rawValue
      item.state = color == ink ? .on : .off
      item.image = ink.swatchImage
    }
    return menu
  }

  private func chooseInk() {
    inkMenu().popUp(
      positioning: nil, at: NSPoint(x: swatch.frame.minX, y: swatch.frame.minY), in: self)
  }

  @objc private func changeColor(_ sender: NSMenuItem) {
    if let ink = Ink(rawValue: sender.tag) { send(.ink(ink)) }
  }

  override var acceptsFirstResponder: Bool { true }
  override var focusRingMaskBounds: NSRect {
    NSRect(x: 6, y: expanded ? 46 : 8, width: 17, height: 30)
  }

  override func drawFocusRingMask() {
    NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 6, yRadius: 6).fill()
  }

  fileprivate func navigate(_ event: NSEvent, from current: NSView) -> Bool {
    guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
      return false
    }
    switch Int(event.keyCode) {
    case kVK_Tab:
      let items: [NSView] =
        [self] + subviews.compactMap { $0 as? ToolButton }.filter { $0.isEnabled && !$0.isHidden }
      let index = items.firstIndex(of: current) ?? 0
      let delta = event.modifierFlags.contains(.shift) ? -1 : 1
      window?.makeFirstResponder(items[(index + delta + items.count) % items.count])
      return true
    case kVK_Escape:
      window?.makeFirstResponder(superview?.superview)
      return true
    default: return false
    }
  }

  override func keyDown(with event: NSEvent) {
    if navigate(event, from: self) { return }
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
