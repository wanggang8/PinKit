import AppKit
import Carbon.HIToolbox

@MainActor
final class PinBoard {
  private(set) var windows: [PinWindow] = []
  let clipboard: Clipboard
  let saves = SaveCoordinator()
  var onReturn: () -> Void = {}
  var targetScreen: () -> NSScreen? = {
    NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
  }
  var capturing = false {
    didSet {
      for window in windows {
        window.level = capturing ? .pinKitCaptureReference : .pinKitReference
      }
    }
  }
  var hidden = false {
    didSet {
      guard hidden != oldValue else { return }
      for pin in windows {
        if hidden { pin.orderOut(nil) } else { pin.orderFront(nil) }
      }
    }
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
    if capturing { window.level = .pinKitCaptureReference }
    windows.append(window)
    window.makeKeyAndOrderFront(nil)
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
  private var labels: [(NSControl, String)] = []
  private let dimensions: String
  private(set) lazy var controlSurface = ToolbarSurface(controls: controls, radius: 19)
  var imageOpacity: CGFloat { picture.alphaValue }
  private let percent = NSButton()
  private let opacity = NSSlider()
  private var original = CGSize.zero
  private(set) var zoom: CGFloat = 1
  var onClose: () -> Void = {}
  override var canBecomeKey: Bool { true }

  init(
    clip: Clip, screen: NSScreen, offset: Int, clipboard: Clipboard,
    saves: SaveCoordinator = SaveCoordinator()
  ) throws {
    let image = try clip.image()
    dimensions = "\(image.width) × \(image.height)"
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
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    let area = screen.visibleFrame
    let scale = min(
      1 / screen.backingScaleFactor, (area.width - 16) / CGFloat(image.width),
      (area.height - 16) / CGFloat(image.height))
    original = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
    let origin = CGPoint(
      x: area.midX - original.width / 2 + CGFloat(offset * 24),
      y: area.midY - original.height / 2 - CGFloat(offset * 24))
    picture.image = NSImage(cgImage: image, size: original)
    picture.imageScaling = .scaleAxesIndependently
    picture.wantsLayer = true
    picture.layer?.borderWidth = 1
    picture.layer?.borderColor = NSColor.white.withAlphaComponent(0.75).cgColor
    let root = NSView(frame: NSRect(origin: .zero, size: original))
    picture.frame = root.bounds
    picture.autoresizingMask = [.width, .height]
    root.addSubview(picture)
    root.addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
        owner: picture))
    contentView = root
    setFrame(CGRect(origin: origin, size: original), display: false)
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
    controls.addArrangedSubview(button("doc.on.doc", "复制 ⌘C", #selector(copyPin)))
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
      ("复制", #selector(copyPin)), ("保存 PNG…", #selector(savePin)), ("恢复原始大小", #selector(restore)),
      ("放大", #selector(larger)), ("缩小", #selector(smaller)),
      ("增加透明度", #selector(fade)), ("降低透明度", #selector(brighten)),
      ("关闭贴图", #selector(closePin)),
    ] {
      menu.addItem(withTitle: tr(name), action: action, keyEquivalent: "").target = self
    }
    picture.menu = menu
  }

  func showControls(_ visible: Bool) {
    var size = controls.fittingSize
    size.height = max(38, size.height)
    controlSurface.frame = NSRect(
      x: (frame.width - size.width) / 2, y: 8, width: size.width, height: size.height)
    let focused = (firstResponder as? NSView)?.isDescendant(of: controls) == true
    controlSurface.isHidden =
      (!visible && !focused) || frame.width < size.width + 12 || frame.height < size.height + 16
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
      max(0.4, min(1.6, value)), area.width / original.width, area.height / original.height)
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
    contentView = nil
    onClose()
  }
}

extension CGRect {
  fileprivate var center: CGPoint { CGPoint(x: midX, y: midY) }
}

private final class PinPicture: NSImageView {
  var onHover: (Bool) -> Void = { _ in }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseEntered(with event: NSEvent) { onHover(true) }
  override func mouseExited(with event: NSEvent) { onHover(false) }
  override func mouseDown(with event: NSEvent) {
    guard let pin = window as? PinWindow else { return }
    pin.makeKeyAndOrderFront(nil)
    if event.clickCount == 2 { pin.restore() } else { pin.performDrag(with: event) }
  }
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
