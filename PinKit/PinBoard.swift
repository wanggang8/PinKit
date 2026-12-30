import AppKit
import Carbon.HIToolbox

@MainActor
final class PinBoard {
  private(set) var windows: [PinWindow] = []
  let clipboard: Clipboard
  let saves = SaveCoordinator()
  var onReturn: () -> Void = {}
  var onRecognize: (Clip) -> Void = { _ in }
  var onReview: (Clip) -> Void = { _ in }
  var targetScreen: () -> NSScreen? = {
    NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
  }
  var capturing = false {
    didSet {
      for window in windows {
        window.setCaptureLevel(capturing)
      }
    }
  }
  var hidden = false {
    didSet { if hidden != oldValue && !userHidden { updateVisibility() } }
  }
  var userHidden = false {
    didSet { if userHidden != oldValue { updateVisibility() } }
  }

  private func updateVisibility() {
    for pin in windows {
      if userHidden || hidden {
        pin.orderOut(nil)
      } else {
        pin.restoreOnScreen()
        pin.orderFront(nil)
      }
    }
  }

  func unlockAll() {
    for pin in windows { pin.unlock() }
  }

  init(clipboard: Clipboard) { self.clipboard = clipboard }

  func paste() async throws {
    try pin(await clipboard.readForPin())
  }

  func pin(_ clip: Clip) throws {
    guard let screen = targetScreen() else { throw CaptureError.displayChanged }
    let window = try PinWindow(
      clip: clip, screen: screen, offset: windows.count % 6, clipboard: clipboard, saves: saves)
    window.onClose = { [weak self, weak window] in
      self?.windows.removeAll { $0 === window }
      self?.onReturn()
    }
    window.onReview = { [weak self] in self?.onReview($0) }
    window.onRecognize = { [weak self] in self?.onRecognize($0) }
    window.setCaptureLevel(capturing)
    windows.append(window)
    if !userHidden { window.makeKeyAndOrderFront(nil) }
  }

  func reposition() {
    for pin in windows { pin.restoreOnScreen() }
  }
}

final class PinWindow: NSPanel, NSWindowDelegate {
  let clip: Clip
  private let clipboard: Clipboard
  private let saves: SaveCoordinator
  private let picture = PinPicture()
  private let controls = NSStackView()
  private var accessory: PinAccessory?
  private var labels: [(NSControl, String)] = []
  private let dimensions: String
  private(set) lazy var controlSurface = ToolbarSurface(controls: controls, radius: 19)
  var imageOpacity: CGFloat { picture.alphaValue }
  private let percent = NSButton()
  private let opacity = NSSlider()
  private let original: CGSize
  private let initialZoom: CGFloat
  private var showingPreview: Bool
  private(set) var zoom: CGFloat = 1
  var onClose: () -> Void = {}
  var onRecognize: (Clip) -> Void = { _ in }
  var onReview: (Clip) -> Void = { _ in }
  override var canBecomeKey: Bool { !ignoresMouseEvents }

  init(
    clip: Clip, screen: NSScreen, offset: Int, clipboard: Clipboard,
    saves: SaveCoordinator = SaveCoordinator()
  ) throws {
    guard clip.kind.isImage else { throw CaptureError.render }
    let (source, pixels) = try Clip.source(clip.data)
    dimensions = "\(Int(pixels.width)) × \(Int(pixels.height))"
    let area = screen.visibleFrame
    let scale = min(
      1 / screen.backingScaleFactor, (area.width - 16) / pixels.width,
      (area.height - 16) / pixels.height)
    original = CGSize(width: pixels.width * scale, height: pixels.height * scale)
    let previewScale = min(1, sqrt((1280 * 720) / (pixels.width * pixels.height)))
    initialZoom = min(1, previewScale / (scale * screen.backingScaleFactor))
    showingPreview = initialZoom < 1
    let limit = showingPreview ? Int(ceil(max(pixels.width, pixels.height) * previewScale)) : nil
    let image = try Clip.decode(source: source, maxSize: limit)
    self.saves = saves
    self.clip = clip
    self.clipboard = clipboard
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshLanguage), name: LanguageSettings.changed, object: nil)
    delegate = self
    level = .pinKitReference
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    isMovableByWindowBackground = false
    animationBehavior = .none
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    zoom = initialZoom
    let initial = CGSize(width: original.width * zoom, height: original.height * zoom)
    let origin = CGPoint(
      x: area.midX - initial.width / 2 + CGFloat(offset * 24),
      y: area.midY - initial.height / 2 - CGFloat(offset * 24))
    picture.image = NSImage(cgImage: image, size: initial)
    picture.imageScaling = .scaleAxesIndependently
    picture.wantsLayer = true
    picture.layer?.borderWidth = 1
    picture.layer?.borderColor = NSColor.white.withAlphaComponent(0.75).cgColor
    let root = NSView(frame: NSRect(origin: .zero, size: initial))
    picture.frame = root.bounds
    picture.autoresizingMask = [.width, .height]
    root.addSubview(picture)
    root.addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
        owner: picture))
    contentView = root
    setFrame(CGRect(origin: origin, size: initial), display: false)
    configureToolbar()
    restoreOnScreen()
    makeFirstResponder(picture)
  }

  private func configureToolbar() {
    controls.orientation = .horizontal
    controls.spacing = 5
    controls.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
    func button(_ icon: String, _ name: String, _ action: Selector) -> NSButton {
      let b = NSButton(
        image: NSImage(systemSymbolName: icon, accessibilityDescription: name)!, target: self,
        action: action)
      b.isBordered = false
      labels.append((b, name))
      b.contentTintColor = NSColor(name: nil) { $0.darkControls ? .white : .black }
      b.heightAnchor.constraint(equalToConstant: 26).isActive = true
      b.widthAnchor.constraint(equalToConstant: 25).isActive = true
      return b
    }
    controls.addArrangedSubview(button("minus", "缩小", #selector(smaller)))
    percent.title = "100%"
    percent.isBordered = false
    labels.append((percent, "恢复原始大小"))
    percent.target = self
    percent.action = #selector(restore)
    percent.widthAnchor.constraint(equalToConstant: 44).isActive = true
    controls.addArrangedSubview(percent)
    controls.addArrangedSubview(button("plus", "放大", #selector(larger)))
    opacity.minValue = 0.25
    opacity.maxValue = 1
    opacity.doubleValue = 1
    opacity.target = self
    opacity.action = #selector(changeOpacity)
    labels.append((opacity, "透明度"))
    opacity.widthAnchor.constraint(equalToConstant: 66).isActive = true
    controls.addArrangedSubview(opacity)
    controls.addArrangedSubview(button("text.viewfinder", "复制文字", #selector(recognize)))
    controls.addArrangedSubview(button("doc.on.doc", "复制图片 ⌘C", #selector(copyPin)))
    controls.addArrangedSubview(button("lock", "锁定并穿透", #selector(lockPin)))
    controls.addArrangedSubview(button("xmark", "关闭贴图", #selector(closePin)))
    controls.setFrameSize(controls.fittingSize)
    contentView?.addSubview(controlSurface)
    controlSurface.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
    picture.onHover = { [weak self] visible in self?.showControls(visible) }
    refreshLanguage()
    showControls(false)
  }

  @objc private func refreshLanguage() {
    title = tr("贴图 · %@", dimensions)
    picture.setAccessibilityLabel(title)
    for (control, key) in labels {
      control.toolTip = tr(key)
      control.setAccessibilityLabel(control.toolTip)
      (control as? NSButton)?.image?.accessibilityDescription = control.toolTip
    }
    let menu = NSMenu()
    for (name, action) in [
      ("复制图片", #selector(copyPin)), ("保存 PNG…", #selector(savePin)), ("复制文字", #selector(recognize)),
      ("编辑文字…", #selector(review)),
      ("锁定并穿透", #selector(lockPin)), ("恢复原始大小", #selector(restore)),
      ("放大", #selector(larger)), ("缩小", #selector(smaller)),
      ("增加透明度", #selector(fade)), ("降低透明度", #selector(brighten)),
      ("关闭贴图", #selector(closePin)),
    ] {
      menu.addItem(withTitle: tr(name), action: action, keyEquivalent: "").target = self
    }
    menu.addItem(.separator())
    menu.addItem(withTitle: tr("按住 ⌥ 拖出图片"), action: nil, keyEquivalent: "").isEnabled = false
    picture.menu = menu
    accessory?.configure(for: self, menu: menu)
  }

  @objc private func review() { onReview(clip) }
  @objc private func recognize() { onRecognize(clip) }

  @objc private func lockPin() {
    if isKeyWindow { orderOut(nil) }
    ignoresMouseEvents = true
    showControls(false)
    orderFront(nil)
  }

  @objc func unlock() {
    guard ignoresMouseEvents else { return }
    ignoresMouseEvents = false
    showControls(false)
  }

  func setCaptureLevel(_ capturing: Bool) {
    level = capturing ? .pinKitCaptureReference : .pinKitReference
    accessory?.level = level
  }

  func showControls(_ visible: Bool) {
    var size = controls.fittingSize
    size.height = max(38, size.height)
    controlSurface.frame = NSRect(
      x: (frame.width - size.width) / 2, y: 8, width: size.width, height: size.height)
    let focused = (firstResponder as? NSView)?.isDescendant(of: controls) == true
    let compact = frame.width < size.width + 12 || frame.height < size.height + 16
    controlSurface.isHidden = ignoresMouseEvents || compact || (!visible && !focused)
    guard compact || ignoresMouseEvents else {
      removeAccessory()
      return
    }
    if accessory == nil {
      let panel = PinAccessory()
      panel.level = level
      panel.collectionBehavior = collectionBehavior
      panel.appearanceSource = self
      accessory = panel
    }
    accessory?.configure(for: self, menu: picture.menu)
    accessory?.position(beside: self)
    if let accessory, accessory.parent == nil {
      addChildWindow(accessory, ordered: .above)
    }
  }

  private func removeAccessory() {
    guard let accessory else { return }
    removeChildWindow(accessory)
    accessory.close()
    self.accessory = nil
  }

  func windowDidMove(_ notification: Notification) {
    accessory?.position(beside: self)
  }

  func restoreOnScreen() {
    guard let area = (screen ?? NSScreen.main)?.visibleFrame else { return }
    let factor = min(1, area.width / frame.width, area.height / frame.height)
    zoom *= factor
    var target = CGRect(
      origin: frame.origin, size: CGSize(width: frame.width * factor, height: frame.height * factor)
    )
    target.origin.x = min(max(area.minX, target.minX), area.maxX - target.width)
    target.origin.y = min(max(area.minY, target.minY), area.maxY - target.height)
    setFrame(target, display: true)
    percent.attributedTitle = NSAttributedString(
      string: "\(Int((zoom*100).rounded()))%",
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
        .foregroundColor: NSColor(name: nil) { $0.darkControls ? .white : .black },
      ])
    showControls(!controlSurface.isHidden)
  }

  func resize(to value: CGFloat, anchor: CGPoint) {
    guard let area = screen?.visibleFrame else { return }
    let factor = min(
      max(0.4 * initialZoom, min(1.6, value)), area.width / original.width,
      area.height / original.height)
    if showingPreview && factor > initialZoom {
      do {
        picture.image = NSImage(cgImage: try clip.image(), size: original)
        showingPreview = false
      } catch {
        showError(error, title: tr("无法贴图"))
        return
      }
    }
    let ratio = factor / zoom
    let origin = CGPoint(
      x: frame.minX + anchor.x * (1 - ratio), y: frame.minY + anchor.y * (1 - ratio))
    zoom = factor
    setFrame(
      CGRect(
        origin: origin,
        size: CGSize(width: original.width * factor, height: original.height * factor)),
      display: true)
    restoreOnScreen()
    showControls(true)
  }

  @objc private func smaller() { resize(to: zoom - 0.1, anchor: picture.bounds.center) }
  @objc private func larger() { resize(to: zoom + 0.1, anchor: picture.bounds.center) }
  @objc func restore() { resize(to: 1, anchor: picture.bounds.center) }
  @objc func changeOpacity() { picture.alphaValue = opacity.doubleValue }
  func adjustOpacity(_ delta: CGFloat) {
    opacity.doubleValue += delta
    changeOpacity()
  }
  @objc private func fade() { adjustOpacity(-0.1) }
  @objc private func brighten() { adjustOpacity(0.1) }
  @objc private func closePin() { close() }

  func dragPayload() throws -> NSPasteboardItem {
    let item = NSPasteboardItem()
    guard item.setData(clip.data, forType: .png),
      clip.canRecord || item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
    else { throw CaptureError.clipboard }
    return item
  }

  @objc func copyPin() {
    do { try clipboard.copy(clip) } catch { showError(error, title: tr("未能复制贴图")) }
  }
  @objc private func savePin() {
    Task {
      do { _ = try await saves.perform { try await ImageOutput.save(self.clip.data) } } catch {
        showError(error, title: tr("未能保存贴图"))
      }
    }
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else {
      return false
    }
    switch Int(event.keyCode) {
    case kVK_ANSI_C: copyPin()
    case kVK_ANSI_S: savePin()
    default: return false
    }
    return true
  }
  override func cancelOperation(_ sender: Any?) { close() }
  func windowWillClose(_ notification: Notification) {
    removeAccessory()
    contentView = nil
    onClose()
  }
}

extension CGRect {
  fileprivate var center: CGPoint { CGPoint(x: midX, y: midY) }
}

private final class PinPicture: NSImageView, NSDraggingSource {
  private var dragStart: NSEvent?
  var onHover: (Bool) -> Void = { _ in }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseEntered(with event: NSEvent) { onHover(true) }
  override func mouseExited(with event: NSEvent) { onHover(false) }
  override func mouseDown(with event: NSEvent) {
    guard let pin = window as? PinWindow else { return }
    pin.makeKeyAndOrderFront(nil)
    dragStart = nil
    if event.modifierFlags.contains(.option) {
      dragStart = event
    } else if event.clickCount == 2 {
      pin.restore()
    } else {
      pin.performDrag(with: event)
    }
  }
  override func mouseUp(with event: NSEvent) { dragStart = nil }
  override func mouseDragged(with event: NSEvent) {
    guard let start = dragStart, let pin = window as? PinWindow else { return }
    dragStart = nil
    do {
      let item = NSDraggingItem(pasteboardWriter: try pin.dragPayload())
      item.setDraggingFrame(bounds, contents: image)
      beginDraggingSession(with: [item], event: start, source: self)
    } catch {
      showError(error, title: tr("未能拖出贴图"))
    }
  }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation { .copy }

  override func scrollWheel(with event: NSEvent) {
    guard let pin = window as? PinWindow else { return }
    let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.002 : 0.05)
    if event.modifierFlags.contains(.command) {
      pin.adjustOpacity(delta)
    } else {
      pin.resize(to: pin.zoom * exp(delta), anchor: event.locationInWindow)
    }
  }
  override func magnify(with event: NSEvent) {
    guard let pin = window as? PinWindow else { return }
    pin.resize(to: pin.zoom * (1 + event.magnification), anchor: event.locationInWindow)
  }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == kVK_Escape { window?.close() } else { super.keyDown(with: event) }
  }
}
