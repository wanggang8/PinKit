import AppKit

final class PinAccessory: NSPanel {
  private let button = NSButton(frame: NSRect(x: 0, y: 0, width: 32, height: 32))

  // AppKit tries to make every child key when ordering the parent front.
  override func makeKey() {}

  init() {
    super.init(
      contentRect: button.frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    animationBehavior = .none
    isOpaque = false
    backgroundColor = .clear
    isExcludedFromWindowsMenu = true
    button.isBordered = false
    button.imagePosition = .imageOnly
    button.contentTintColor = NSColor(name: nil) { $0.darkControls ? .white : .black }
    contentView = ToolbarSurface(controls: button, radius: 16)
  }

  func configure(for pin: PinWindow, menu: NSMenu?) {
    let locked = pin.ignoresMouseEvents
    let label = locked ? tr("解锁贴图") : tr("更多操作")
    button.image = NSImage(
      systemSymbolName: locked ? "lock.fill" : "ellipsis", accessibilityDescription: label)
    button.toolTip = label
    button.setAccessibilityLabel(label)
    button.menu = locked ? nil : menu
    button.target = locked ? pin : self
    button.action = locked ? #selector(PinWindow.unlock) : #selector(showMenu)
  }

  @objc private func showMenu() {
    button.menu?.popUp(positioning: nil, at: .zero, in: button)
  }

  func position(beside pin: PinWindow) {
    guard let area = (pin.screen ?? NSScreen.main)?.visibleFrame else { return }
    let rect = pin.frame
    let width = frame.width
    let height = frame.height
    let gap: CGFloat = 4
    var x = rect.maxX - width
    var y = rect.maxY - height
    if rect.maxX + gap + width <= area.maxX {
      x = rect.maxX + gap
    } else if rect.minX - gap - width >= area.minX {
      x = rect.minX - gap - width
    } else if rect.maxY + gap + height <= area.maxY {
      y = rect.maxY + gap
    } else if rect.minY - gap - height >= area.minY {
      y = rect.minY - gap - height
    }
    setFrameOrigin(
      NSPoint(
        x: min(max(x, area.minX), area.maxX - width),
        y: min(max(y, area.minY), area.maxY - height)))
  }
}
