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
  private let seam = ScrollSeamView()
  @Published var join: ScrollJoin? {
    didSet {
      seam.join = join
      border.ignoresMouseEvents = join == nil
    }
  }
  var onAdjust: () -> Void = {}
  var onApply: (ScrollJoin) -> Void = { _ in }
  private let area: CGRect
  private let screen: CGRect
  @Published private(set) var progress: ScrollStitcher.Progress?
  @Published private(set) var interruption: Error?
  @Published var finishing = false
  var hasFrame: Bool { progress != nil }
  var onDone: () -> Void = {}
  var onCancel: () -> Void = {}

  init(area: CGRect, screen: CGRect) {
    self.area = area
    self.screen = screen.insetBy(dx: 8, dy: 8)
    border = NSPanel(
      contentRect: area.insetBy(dx: -2, dy: -2), styleMask: [.borderless, .nonactivatingPanel],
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
    seam.frame = outline.bounds.insetBy(dx: 2, dy: 2)
    outline.addSubview(seam)
    picture.imageScaling = .scaleProportionallyUpOrDown
    picture.wantsLayer = true
    picture.layer?.borderWidth = 1
    picture.layer?.borderColor = NSColor.white.cgColor
    preview.contentView = picture
    controls.onDone = { [weak self] in
      guard let self else { return }
      if let join { onApply(join) } else { onDone() }
    }
    controls.onCancel = { [weak self] in
      guard let self else { return }
      if join != nil { join = nil } else { onCancel() }
    }
  }

  var controlsCoverCenter: Bool {
    controls.frame.contains(CGPoint(x: area.midX, y: area.midY))
  }

  func windowBelow(at point: CGPoint) -> Int {
    var top = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
    if top == controls.windowNumber {
      top = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: top)
    }
    if top == border.windowNumber {
      top = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: top)
    }
    return top
  }

  func show(autoScroll: AutoScroll = AutoScroll()) {
    let width = min(536, screen.width)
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
    let host = NSHostingView(
      rootView: ScrollBar(model: self, autoScroll: autoScroll).frame(width: width, height: height))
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
    interruption = error
  }

  func close() {
    join = nil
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
  @ObservedObject var autoScroll: AutoScroll
  @ObservedObject private var language = LanguageSettings.shared
  @State private var settingsUnavailable = false

  private var canAdjust: Bool {
    model.progress?.status == .tooFast && model.interruption == nil && !model.finishing
  }

  private var autoAction: (title: String, label: String) {
    if canAdjust { return (tr("手动补帧…"), tr("调整重叠并补帧")) }
    return switch autoScroll.state {
    case .permission: (tr("授权设置…"), PrivacyPane.appControl.name)
    case .running: (tr("暂停"), tr("暂停自动滚动"))
    case .paused, .stalled, .covered: (tr("继续"), tr("继续自动滚动"))
    default: (tr("自动滚动"), tr("自动向下滚动"))
    }
  }

  private var message: String {
    if model.finishing { return tr("正在拼接…") }
    if let interruption = model.interruption {
      switch interruption as? ScrollTargetError {
      case .changed: return tr("窗口已移动或被遮挡，可保留已截内容")
      case .switched: return tr("已切换应用，可保留已截内容")
      default: return tr("截图中断，可保留已截内容")
      }
    }
    switch autoScroll.state {
    case .running: return tr("正在向下滚动…")
    case .paused: return tr("已暂停，可手动滚动")
    case .stalled: return tr("没有新内容，可继续或完成")
    case .permission:
      if settingsUnavailable { return tr("请在系统设置的隐私与安全中打开「%@」。", PrivacyPane.appControl.name) }
      return tr("未获自动滚动权限，可手动滚动")
    case .covered: return tr("请移开工具栏，再点继续")
    case .blocked: return tr("无法自动滚动，请手动滚动")
    default: break
    }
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
      if let join = Binding($model.join) {
        ScrollJoinControls(join: join, cancel: { model.join = nil }, apply: model.onApply)
      } else {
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
        Button {
          if canAdjust {
            model.onAdjust()
          } else if autoScroll.state == .permission {
            settingsUnavailable = !PrivacyPane.appControl.open()
          } else {
            autoScroll.toggle()
          }
        } label: {
          Text(autoAction.title).frame(minWidth: 72)
        }
        .accessibilityLabel(autoAction.label).help(autoAction.label)
        .disabled(!canAdjust && !autoScroll.state.canToggle)
        Button(tr("取消"), action: model.onCancel).help(tr("取消截图"))
        Button(tr("完成"), action: model.onDone).primaryAction()
          .disabled(!model.hasFrame || model.finishing)
      }
    }.padding(.horizontal, 14).frame(maxWidth: .infinity, maxHeight: .infinity)
      .floatingControls(radius: 22)
  }
}
