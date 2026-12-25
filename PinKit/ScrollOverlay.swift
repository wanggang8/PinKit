import AppKit
import Carbon.HIToolbox
import SwiftUI

private final class ScrollControls: NSPanel {
  override var canBecomeKey: Bool { true }
  var onDone: () -> Void = {}
  var onCancel: () -> Void = {}
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown {
      switch Int(event.keyCode) {
      case kVK_Escape:
        onCancel()
        return
      case kVK_Return, kVK_ANSI_KeypadEnter:
        if !event.isARepeat { onDone() }
        return
      default: break
      }
    }
    super.sendEvent(event)
  }
}

@MainActor
final class ScrollOverlay: ObservableObject {
  private let border: NSPanel
  private let preview: NSPanel
  private let controls: ScrollControls
  private let picture = NSImageView()
  private let area: CGRect
  private let screen: CGRect
  @Published private(set) var progress: ScrollStitcher.Progress?
  @Published private(set) var stopped = false
  @Published var finishing = false
  var hasFrame: Bool { progress != nil }
  var onDone: () -> Void = {}
  var onCancel: () -> Void = {}

  init(area: CGRect, screen: CGRect) {
    self.area = area
    self.screen = screen.insetBy(dx: 8, dy: 8)
    border = NSPanel(
      contentRect: area.insetBy(dx: -2, dy: -2), styleMask: .borderless,
      backing: .buffered, defer: false)
    preview = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    controls = ScrollControls(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    controls.becomesKeyOnlyIfNeeded = true
    controls.isMovableByWindowBackground = true
    for panel in [border, preview, controls] {
      panel.isReleasedWhenClosed = false
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hidesOnDeactivate = false
      panel.hasShadow = panel !== border
      panel.ignoresMouseEvents = panel !== controls
      panel.level = .pinKitCapture
      panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    }
    let outline = border.contentView!
    outline.wantsLayer = true
    outline.layer?.borderColor = NSColor.systemBlue.cgColor
    outline.layer?.borderWidth = 2
    picture.imageScaling = .scaleProportionallyUpOrDown
    picture.wantsLayer = true
    picture.layer?.borderWidth = 1
    picture.layer?.borderColor = NSColor.white.cgColor
    preview.contentView = picture
    controls.onDone = { [weak self] in self?.onDone() }
    controls.onCancel = { [weak self] in self?.onCancel() }
  }

  func windowBelow(at point: CGPoint) -> Int {
    let top = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
    guard top == controls.windowNumber else { return top }
    return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: top)
  }

  func show() {
    let width = min(438, screen.width)
    let height: CGFloat = 66
    let x = max(screen.minX, min(area.midX - width / 2, screen.maxX - width))
    let y = max(screen.minY, min(area.maxY - height, screen.maxY - height))
    let candidates = [
      CGPoint(x: x, y: area.minY - height - 10),
      CGPoint(x: x, y: area.maxY + 10),
      CGPoint(x: area.maxX + 10, y: y),
      CGPoint(x: area.minX - width - 10, y: y),
    ]
    let size = CGSize(width: width, height: height)
    let pointer = NSEvent.mouseLocation
    let fallback = CGPoint(
      x: pointer.x < screen.midX ? screen.maxX - width : screen.minX,
      y: pointer.y < screen.midY ? screen.maxY - height : screen.minY)
    let origin =
      candidates.first {
        let frame = CGRect(origin: $0, size: size)
        return screen.contains(frame) && !frame.contains(pointer)
      } ?? fallback
    let host = NSHostingView(rootView: ScrollBar(model: self).frame(width: width, height: height))
    host.sizingOptions = []
    controls.contentView = host
    controls.setFrame(CGRect(origin: origin, size: size), display: false)
    border.orderFront(nil)
    controls.orderFront(nil)
  }

  func update(_ value: ScrollStitcher.Progress) {
    progress = value
    let ratio = CGFloat(value.width) / CGFloat(value.height)
    let height = min(120 / ratio, screen.height * 0.6)
    let width = height * ratio
    let y = min(screen.maxY - height, max(screen.minY, area.maxY - height))
    let xs = [area.maxX + 12, area.minX - width - 12, screen.maxX - width, screen.minX]
    guard
      let frame = xs.map({ CGRect(x: $0, y: y, width: width, height: height).integral })
        .first(where: { screen.contains($0) && !$0.intersects(controls.frame) })
    else {
      preview.orderOut(nil)
      return
    }
    picture.image = NSImage(cgImage: value.preview, size: frame.size)
    preview.setFrame(frame, display: true)
    if !preview.isVisible { preview.order(.below, relativeTo: controls.windowNumber) }
  }

  func interrupted(_ error: Error) {
    NSLog("Scroll capture stopped: %@", error.localizedDescription)
    stopped = true
  }

  func close() {
    controls.contentView = nil
    picture.image = nil
    for panel in [controls, preview, border] { panel.close() }
  }
}

private struct ScrollGrip: NSViewRepresentable {
  final class Handle: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
  }

  func makeNSView(context: Context) -> Handle { Handle() }
  func updateNSView(_ nsView: Handle, context: Context) {}
}

private struct ScrollBar: View {
  @ObservedObject var model: ScrollOverlay
  @ObservedObject private var language = LanguageSettings.shared
  private var message: String {
    if model.finishing { return tr("正在拼接…") }
    if model.stopped { return tr("截图中断，可保留已截内容") }
    switch model.progress?.status {
    case nil: return tr("正在准备滚动截图…")
    case .ready: return tr("在选区内向上或向下滚动")
    case .down: return tr("继续向下滚动")
    case .up: return tr("继续向上滚动")
    case .tooFast: return tr("未接上，请往回滚一点")
    case .reversed: return tr("请沿原方向继续滚动")
    case .limit: return tr("已达上限，可保留已截内容")
    }
  }
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "line.3.horizontal")
        .foregroundStyle(.primary).frame(width: 20, height: 36)
        .overlay { ScrollGrip() }.help(tr("拖动工具栏"))
      VStack(alignment: .leading, spacing: 3) {
        Text(message).fontWeight(.medium).lineLimit(2)
        if let p = model.progress {
          HStack(spacing: 4) {
            if p.status == .up || p.status == .down {
              Image(systemName: p.status == .up ? "arrow.up" : "arrow.down")
            }
            Text(verbatim: "\(p.width) × \(p.height) px")
          }.font(.caption.monospacedDigit())
        }
      }
      Spacer(minLength: 0)
      Button(tr("取消"), action: model.onCancel).help(tr("取消截图"))
      Button(tr("完成"), action: model.onDone).primaryAction()
        .disabled(!model.hasFrame || model.finishing)
    }.padding(.horizontal, 14).frame(maxWidth: .infinity, maxHeight: .infinity)
      .floatingControls(radius: 22)
  }
}
