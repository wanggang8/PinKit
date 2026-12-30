import AppKit
@preconcurrency import ScreenCaptureKit
import VideoToolbox

enum ScrollTargetError: LocalizedError {
  case missing, changed, outside, inactive, switched

  var errorDescription: String? {
    switch self {
    case .missing: tr("请在要滚动的窗口内重新框选。")
    case .switched: tr("应用已切换，滚动截图已停止。")
    case .changed: tr("原窗口已移动或被遮挡，请重新框选。")
    case .outside: tr("选区超出了窗口，请只框选窗口内可滚动的内容。")
    case .inactive: tr("无法激活选中的窗口，请先点一下该窗口再框选。")
    }
  }
}

struct ScrollTarget: Equatable {
  let id: Int
  let application: NSRunningApplication
  let frame: CGRect

  @MainActor static func below(_ panel: NSWindow, area: CGRect) throws -> ScrollTarget {
    let center = CGPoint(x: area.midX, y: area.midY)
    let id = NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: panel.windowNumber)
    let target = try resolve(id: id)
    guard let primary = NSScreen.screens.first else { throw ScrollTargetError.missing }
    let region = CGRect(
      x: area.minX, y: primary.frame.maxY - area.maxY, width: area.width, height: area.height)
    guard target.frame.insetBy(dx: -1, dy: -1).contains(region) else {
      throw ScrollTargetError.outside
    }
    return target
  }

  @MainActor func validate(windowAtCenter: Int) throws {
    guard NSWorkspace.shared.frontmostApplication == application else {
      throw ScrollTargetError.switched
    }
    guard windowAtCenter == id, (try? Self.resolve(id: id)) == self else {
      throw ScrollTargetError.changed
    }
  }

  @MainActor static func resolve(id: Int) throws -> ScrollTarget {
    guard id > 0, let windowID = CGWindowID(exactly: id),
      let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]],
      let row = info.first, let pid = row[kCGWindowOwnerPID as String] as? pid_t,
      let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
      let bounds = row[kCGWindowBounds as String] as? [String: Any],
      let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
    else { throw ScrollTargetError.missing }
    return ScrollTarget(id: id, application: app, frame: frame)
  }
}

private final class ScrollFrames: NSObject, SCStreamOutput, SCStreamDelegate {
  let buffer = ScrollFrameBuffer()

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    buffer.input.finish(throwing: error)
  }

  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
    of type: SCStreamOutputType
  ) {
    guard type == .screen, sample.isValid,
      let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
      let code = attachments.first?[.status] as? Int,
      SCFrameStatus(rawValue: code) == .complete,
      let pixelBuffer = sample.imageBuffer
    else { return }
    let receivedAt = ContinuousClock.now
    var image: CGImage?
    guard VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &image) == noErr,
      let image
    else {
      buffer.input.finish(throwing: CaptureError.render)
      return
    }
    buffer.submit(image, receivedAt: receivedAt)
  }
}

@MainActor
final class ScrollCapture {
  typealias Source =
    @MainActor (Display, CGRect) async throws -> (SCContentFilter, SCStreamConfiguration)

  private func applicationSource(_ display: Display, _ rect: CGRect) async throws -> (
    SCContentFilter, SCStreamConfiguration
  ) {
    guard let target, target.application != .current, !target.application.isTerminated else {
      throw ScrollTargetError.changed
    }
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    guard let screen = content.displays.first(where: { $0.displayID == display.id }),
      Display.connected.contains(display)
    else { throw CaptureError.displayChanged }
    guard
      let window = content.windows.first(where: {
        Int($0.windowID) == target.id
          && $0.owningApplication?.processID == target.application.processIdentifier
      })
    else { throw ScrollTargetError.changed }
    let filter = SCContentFilter(display: screen, including: [window])
    let config = SCStreamConfiguration()
    config.sourceRect = Self.sourceRect(pixels: rect, scale: CGFloat(filter.pointPixelScale))
    let region = config.sourceRect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
    guard window.frame.insetBy(dx: -1, dy: -1).contains(region) else {
      throw ScrollTargetError.outside
    }
    config.width = Int(rect.width)
    config.height = Int(rect.height)
    return (filter, config)
  }

  static func sourceRect(pixels: CGRect, scale: CGFloat) -> CGRect {
    // Both coordinates are display-local and top-down, including on secondary screens.
    pixels.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
  }

  private let target: ScrollTarget?
  private let center: CGPoint
  private let feed = ScrollFrames()
  private let stitcher = ScrollStitcher()
  private let autoScroll: AutoScroll
  private let overlay: ScrollOverlay
  var progress: ScrollStitcher.Progress? { overlay.progress }
  private var task: Task<Void, Never>?
  private var adjustmentTask: Task<Void, Never>?
  var onFinish: (Result<CGImage, Error>?) -> Void = { _ in }
  var onCopyRequested: () -> Void = {}

  init(
    area: CGRect, screen: CGRect, target: ScrollTarget? = nil, autoScroll: AutoScroll = AutoScroll()
  ) {
    self.target = target
    self.autoScroll = autoScroll
    center = CGPoint(x: area.midX, y: area.midY)
    overlay = ScrollOverlay(area: area, screen: screen)
    overlay.onAdjust = { [weak self] in self?.adjust() }
    overlay.onApply = { [weak self] in self?.adjust($0) }
    overlay.onDone = { [weak self] in self?.complete() }
    overlay.onCopy = { [weak self] in self?.complete(copy: true) }
    overlay.onCancel = { [weak self] in
      self?.autoScroll.end()
      self?.onFinish(nil)
    }
    if let target, target.application != .current {
      let distance = min(240, area.height / 3)
      autoScroll.post = { [weak self] direction in
        guard let self else { throw CancellationError() }
        guard !self.overlay.controlsCoverCenter else { throw ScrollWheelError.covered }
        try ScrollWheel.post(to: target, at: self.center, distance: distance, direction: direction)
      }
      autoScroll.onInterrupt = { [weak self] in self?.interrupt($0) }
    }
  }

  private func adjust(_ join: ScrollJoin? = nil) {
    guard adjustmentTask == nil, overlay.interruption == nil, !overlay.finishing else { return }
    adjustmentTask = Task {
      defer { adjustmentTask = nil }
      do {
        try checkFocus()
        if let join {
          let progress = try await stitcher.accept(join)
          try Task.checkCancellation()
          overlay.join = nil
          overlay.update(progress)
          autoScroll.update(progress.status, height: progress.height, receivedAt: .now)
          if progress.status == .limit { feed.buffer.input.finish() }
        } else {
          let candidate = await stitcher.adjustment()
          try Task.checkCancellation()
          overlay.join = candidate
        }
      } catch {
        if !Task.isCancelled { interrupt(error) }
      }
    }
  }

  private func checkFocus() throws {
    try Task.checkCancellation()
    try target?.validate(windowAtCenter: overlay.windowBelow(at: center))
  }

  private func handOff(dismissing selectionWindow: Int?) async throws {
    try Task.checkCancellation()
    guard let target = target?.application, target != .current else { return }
    let workspace = NSWorkspace.shared
    if workspace.frontmostApplication == .current {
      NSApp.yieldActivation(to: target)
      guard target.activate() else { throw ScrollTargetError.inactive }
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while true {
      let front = workspace.frontmostApplication
      if front == target {
        guard let selectionWindow, overlay.windowBelow(at: center) == selectionWindow else { break }
      } else if front != nil, front != .current {
        throw ScrollTargetError.switched
      }
      guard ContinuousClock.now < deadline else {
        throw front == target ? ScrollTargetError.changed : ScrollTargetError.inactive
      }
      try await Task.sleep(for: .milliseconds(16))
    }
    try checkFocus()
    workspace.notificationCenter.addObserver(
      self, selector: #selector(targetResigned),
      name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
  }

  @objc private func targetResigned(_ notification: Notification) {
    guard
      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
      app == target?.application
    else { return }
    interrupt(ScrollTargetError.switched)
  }

  func start(
    display: Display, rect: CGRect, dismissing selectionWindow: Int? = nil, source: Source? = nil
  ) {
    overlay.show(autoScroll: autoScroll)
    task = Task {
      do {
        guard rect.height <= CGFloat(ScrollStitcher.maximumHeight),
          rect.width * rect.height <= CGFloat(Clip.maximumPixels)
        else {
          throw ClipboardError.tooLarge
        }
        try await handOff(dismissing: selectionWindow)
        let (filter, config) = try await (source ?? applicationSource)(display, rect)
        try checkFocus()
        config.showsCursor = false
        config.colorSpaceName = CGColorSpace.sRGB
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: ScrollFrameBuffer.framesPerSecond)
        config.queueDepth = 3
        let stream = SCStream(filter: filter, configuration: config, delegate: feed)
        try stream.addStreamOutput(
          feed, type: .screen, sampleHandlerQueue: DispatchQueue(label: "PinKit.scroll"))
        try await stream.startCapture()
        do {
          defer {
            autoScroll.end()
            adjustmentTask?.cancel()
            overlay.join = nil
          }
          for try await _ in feed.buffer.updates {
            guard
              let (image, receivedAt) = try await feed.buffer.take(after: autoScroll.stepToSettle)
            else { continue }
            try checkFocus()
            guard image.width == Int(rect.width), image.height == Int(rect.height) else {
              throw CaptureError.displayChanged
            }
            guard adjustmentTask == nil, overlay.join == nil else { continue }
            let automatic = autoScroll.lastPost.flatMap {
              receivedAt > $0 ? autoScroll.requested : nil
            }
            if let progress = try await stitcher.append(image, automatic: automatic) {
              try Task.checkCancellation()
              overlay.update(progress)
              autoScroll.update(progress.status, height: progress.height, receivedAt: receivedAt)
              if progress.status == .limit { break }
            }
          }
        } catch {
          try? await stream.stopCapture()
          throw error
        }
        try await stream.stopCapture()
      } catch {
        guard !Task.isCancelled else { return }
        if !overlay.hasFrame {
          onFinish(error is CancellationError ? nil : .failure(error))
          return
        }
        overlay.interrupted(error)
      }
    }
  }

  func interrupt(_ error: Error) {
    autoScroll.end()
    adjustmentTask?.cancel()
    if !overlay.hasFrame {
      onFinish(.failure(error))
    } else {
      feed.buffer.input.finish(throwing: error)
    }
  }

  func complete(copy: Bool = false) {
    guard overlay.hasFrame, !overlay.finishing, adjustmentTask == nil, overlay.join == nil else {
      return
    }
    if copy { onCopyRequested() }
    autoScroll.end()
    overlay.finishing = true
    feed.buffer.input.finish()
    let capture = task
    task = Task {
      await capture?.value
      guard !Task.isCancelled else { return }
      do {
        let image = try await stitcher.finish()
        try Task.checkCancellation()
        onFinish(.success(image))
      } catch { if !Task.isCancelled { onFinish(.failure(error)) } }
    }
  }

  func close() {
    autoScroll.end()
    adjustmentTask?.cancel()
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    onFinish = { _ in }
    task?.cancel()
    feed.buffer.input.finish()
    overlay.close()
  }
}
