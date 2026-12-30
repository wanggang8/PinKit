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
  private let viewport = CALayer()
  #if DEBUG
    fileprivate(set) var buttonFrames: [String: CGRect] = [:]
  #endif
  private(set) var initialHeight = 0
  private var growingUp = false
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
  var onCopy: () -> Void = {}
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
    picture.layer?.cornerRadius = 7
    picture.layer?.masksToBounds = true
    viewport.borderWidth = 2
    viewport.cornerRadius = 5
    viewport.borderColor = NSColor.controlAccentColor.cgColor
    picture.layer?.addSublayer(viewport)
    preview.contentView = picture
    controls.onDone = { [weak self] in
      guard let self else { return }
      if let join { onApply(join) } else if hasFrame && !finishing { onCopy() }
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
    let width = min(608, screen.width)
    let height: CGFloat = 62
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
    let available = candidates.filter { screen.contains(CGRect(origin: $0, size: size)) }
    let origin =
      available.first { !CGRect(origin: $0, size: size).contains(pointer) }
      ?? available.first ?? fallback
    let host = NSHostingView(
      rootView: ScrollBar(model: self, autoScroll: autoScroll).frame(width: width, height: height))
    host.sizingOptions = []
    controls.contentView = host
    controls.setFrame(CGRect(origin: origin, size: size), display: false)
    border.orderFront(nil)
    controls.orderFront(nil)
  }

  func update(_ value: ScrollStitcher.Progress) {
    if progress == nil { initialHeight = value.height }
    if value.status == .up || value.status == .down { growingUp = value.status == .up }
    progress = value
    let ratio = CGFloat(value.width) / CGFloat(value.height)
    let height = min(120 / ratio, screen.height * 0.6)
    let width = height * ratio
    let y = min(screen.maxY - height, max(screen.minY, area.maxY - height))
    let x = min(screen.maxX - width, max(screen.minX, area.maxX - width))
    let origins = [
      CGPoint(x: area.maxX + 12, y: y), CGPoint(x: area.minX - width - 12, y: y),
      CGPoint(x: x, y: area.maxY + 12), CGPoint(x: x, y: area.minY - height - 12),
    ]
    let size = CGSize(width: width, height: height)
    guard
      let frame = origins.map({ CGRect(origin: $0, size: size).integral })
        .first(where: { screen.contains($0) && !$0.intersects(controls.frame) })
    else {
      preview.orderOut(nil)
      return
    }
    picture.image = NSImage(cgImage: value.preview, size: frame.size)
    preview.setFrame(frame, display: true)
    let visible = frame.height * CGFloat(initialHeight) / CGFloat(value.height)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    viewport.isHidden = value.height == initialHeight
    viewport.frame = CGRect(
      x: 0, y: growingUp == picture.isFlipped ? 0 : frame.height - visible,
      width: frame.width, height: visible)
    CATransaction.commit()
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

extension View {
  @MainActor fileprivate func scrollButton(_ id: String, in overlay: ScrollOverlay) -> some View {
    let button = accessibilityIdentifier(id)
    #if DEBUG
      return button.onGeometryChange(for: CGRect.self) {
        $0.frame(in: .named("scrollBar"))
      } action: {
        overlay.buttonFrames[id] = $0
      }
    #else
      return button
    #endif
  }
}

private struct ScrollBar: View {
  @ObservedObject var model: ScrollOverlay
  @ObservedObject var autoScroll: AutoScroll
  @ObservedObject private var language = LanguageSettings.shared
  @State private var settingsUnavailable = false

  private var canAdjust: Bool {
    model.progress?.status == .tooFast && model.interruption == nil && !model.finishing
  }

  private var direction: ScrollDirection {
    autoScroll.direction ?? autoScroll.requested
  }

  private var choosing: Bool {
    !model.finishing && model.interruption == nil && autoScroll.direction == nil
      && model.progress?.status == .ready
      && [.manual, .paused, .stalled].contains(autoScroll.state)
  }

  private var status: (symbol: String, title: String) {
    if model.finishing { return ("photo.stack", tr("正在拼接…")) }
    if let interruption = model.interruption {
      switch interruption as? ScrollTargetError {
      case .changed: return ("macwindow", tr("窗口已移动或被遮挡，可保留已截内容"))
      case .switched: return ("macwindow", tr("已切换应用，可保留已截内容"))
      default: return ("exclamationmark.circle", tr("截图中断，可保留已截内容"))
      }
    }
    switch autoScroll.state {
    case .running:
      return direction == .up
        ? ("arrow.up", tr("正在向上滚动…")) : ("arrow.down", tr("正在向下滚动…"))
    case .permission: return ("lock", tr("自动滚动暂不可用"))
    case .covered: return ("hand.draw", tr("请移开工具栏，再点继续"))
    case .blocked: return ("hand.raised", tr("无法自动滚动，请手动滚动"))
    case .stalled: return ("pause", autoScroll.direction == nil ? tr("页面没有滚动") : tr("没有新内容，可继续或复制"))
    default: break
    }
    if autoScroll.state == .paused && model.progress?.status != .reversed {
      return ("pause", tr("已暂停"))
    }
    switch model.progress?.status {
    case nil: return ("viewfinder", tr("正在准备滚动截图…"))
    case .ready: return ("viewfinder", tr("框内可手动滚动"))
    case .down: return ("arrow.down", tr("继续向下滚动"))
    case .up: return ("arrow.up", tr("继续向上滚动"))
    case .tooFast: return ("square.stack", tr("未接上，请往回滚一点"))
    case .reversed: return ("pause", tr("画面回退，已暂停拼接"))
    case .limit: return ("checkmark", tr("已达上限，可保留已截内容"))
    }
  }

  private var detail: String {
    if autoScroll.state == .permission, model.interruption == nil {
      if settingsUnavailable { return tr("请在系统设置的隐私与安全中打开「%@」。", PrivacyPane.appControl.name) }
      return tr("已授权请重开拾屏，也可手动滚动")
    }
    if autoScroll.state == .stalled && autoScroll.direction == nil { return tr("可换方向或手动滚动") }
    guard let p = model.progress else { return "" }
    let size = "\(p.width) × \(p.height) px"
    let added = p.height - model.initialHeight
    return added > 0 ? size + "   ·   " + tr("新增 %d px", added) : size
  }

  private var action: (symbol: String, title: String) {
    if canAdjust { return ("slider.horizontal.3", tr("手动补帧…")) }
    switch autoScroll.state {
    case .running: return ("pause.fill", tr("暂停"))
    case .permission: return ("gearshape", tr("授权设置…"))
    case .paused, .stalled, .covered:
      return direction == .up
        ? ("arrow.up", tr("继续向上")) : ("arrow.down", tr("继续向下"))
    default:
      return direction == .up
        ? ("arrow.up", tr("自动向上")) : ("arrow.down", tr("自动向下"))
    }
  }

  private var actionLabel: String {
    if canAdjust { return tr("调整重叠并补帧") }
    switch autoScroll.state {
    case .permission: return PrivacyPane.appControl.name
    case .running: return tr("暂停自动滚动")
    case .paused, .stalled, .covered:
      return direction == .up ? tr("继续自动向上滚动") : tr("继续自动向下滚动")
    default: return direction == .up ? tr("自动向上滚动") : tr("自动向下滚动")
    }
  }

  private func performAction() {
    if canAdjust {
      model.onAdjust()
    } else if autoScroll.state == .permission {
      settingsUnavailable = !PrivacyPane.appControl.open()
    } else {
      autoScroll.toggle()
    }
  }

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "line.3.horizontal")
        .foregroundStyle(Color.supportingText).frame(width: 18, height: 36)
        .overlay { ScrollGrip() }.help(tr("拖动工具栏"))
      if let join = Binding($model.join) {
        ScrollJoinControls(join: join, cancel: { model.join = nil }, apply: model.onApply)
      } else {
        let info = status
        HStack(spacing: 8) {
          if !choosing {
            Image(systemName: info.symbol)
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(autoScroll.state == .running ? Color.accentColor : .primary)
              .frame(width: 20)
              .accessibilityHidden(true)
          }
          VStack(alignment: .leading, spacing: 3) {
            Text(info.title).font(.body.weight(.medium)).lineLimit(2)
            let subtitle = detail
            if !subtitle.isEmpty {
              Text(verbatim: subtitle).font(.system(size: 12)).monospacedDigit()
                .foregroundStyle(Color.supportingText).lineLimit(2)
            }
          }
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, alignment: .leading)
        if choosing {
          HStack(spacing: 8) {
            Button {
              autoScroll.toggle(.up)
            } label: {
              Label(tr("自动向上"), systemImage: "arrow.up").fixedSize().frame(minWidth: 70)
            }
            .scrollButton("scroll.up", in: model)
            .help(tr("从下往上截取聊天记录"))
            Button {
              autoScroll.toggle(.down)
            } label: {
              Label(tr("自动向下"), systemImage: "arrow.down").fixedSize().frame(minWidth: 70)
            }
            .scrollButton("scroll.down", in: model)
            .help(tr("自动向下滚动"))
          }
          .fixedSize()
        } else if !model.finishing && model.interruption == nil
          && (canAdjust || autoScroll.state.canToggle)
        {
          let item = action
          Button(action: performAction) {
            Label(item.title, systemImage: item.symbol).fixedSize().frame(minWidth: 76)
          }
          .fixedSize()
          .scrollButton("scroll.action", in: model)
          .help(actionLabel)
          .accessibilityLabel(actionLabel)
        }
        Divider().frame(height: 20)
        Button(tr("取消"), action: model.onCancel).help(tr("取消截图"))
        Button(tr("编辑长图"), action: model.onDone)
          .disabled(!model.hasFrame || model.finishing)
        Button(tr("复制长图"), action: model.onCopy)
          .primaryAction().disabled(!model.hasFrame || model.finishing)
      }
    }.padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
      .coordinateSpace(name: "scrollBar")
      .floatingControls(radius: 22)
  }
}
