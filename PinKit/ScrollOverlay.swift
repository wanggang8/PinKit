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
      contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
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

  func show() {
    let width = min(438, screen.width)
    let height: CGFloat = 66
    let below = area.minY - height - 10
    let above = area.maxY + 10
    let y = below >= screen.minY ? below : above + height <= screen.maxY ? above : screen.minY
    let x = max(screen.minX, min(area.midX - width / 2, screen.maxX - width))
    let host = NSHostingView(rootView: ScrollBar(model: self).frame(width: width, height: height))
    host.sizingOptions = []
    controls.contentView = host
    controls.setFrame(CGRect(x: x, y: y, width: width, height: height), display: false)
    border.orderFront(nil)
    controls.makeKeyAndOrderFront(nil)
  }

  func update(_ value: ScrollStitcher.Progress) {
    progress = value
    let ratio = CGFloat(value.width) / CGFloat(value.height)
    let height = min(120 / ratio, screen.height * 0.6)
    let width = height * ratio
    let right = area.maxX + 12
    let left = area.minX - width - 12
    let x = right + width <= screen.maxX ? right : left >= screen.minX ? left : screen.maxX - width
    let y = min(screen.maxY - height, max(screen.minY, area.maxY - height))
    var frame = CGRect(x: x, y: y, width: width, height: height).integral
    if frame.intersects(controls.frame) { frame.origin.y = screen.maxY - frame.height }
    picture.image = NSImage(cgImage: value.preview, size: frame.size)
    preview.setFrame(frame, display: true)
    if !preview.isVisible { preview.orderFront(nil) }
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
    case .tooFast: return tr("未能拼接，回滚后慢一些")
    case .reversed: return tr("请沿原方向继续滚动")
    case .limit: return tr("已达上限，可保留已截内容")
    }
  }
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: Command.scroll.symbol).font(.title2)
      VStack(alignment: .leading, spacing: 3) {
        Text(message).fontWeight(.medium).lineLimit(2)
        if let p = model.progress {
          Text(verbatim: "\(p.width) × \(p.height)").font(.caption.monospacedDigit())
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
