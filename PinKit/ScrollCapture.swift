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

struct ScrollTarget {
  let id: Int
  let application: NSRunningApplication

  @MainActor static func below(_ panel: NSWindow, area: CGRect) throws -> ScrollTarget {
    let center = CGPoint(x: area.midX, y: area.midY)
    let id = NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: panel.windowNumber)
    guard id > 0, let windowID = CGWindowID(exactly: id),
      let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]],
      let row = info.first, let pid = row[kCGWindowOwnerPID as String] as? pid_t,
      let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
      let bounds = row[kCGWindowBounds as String] as? [String: Any],
      let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
      let primary = NSScreen.screens.first
    else { throw ScrollTargetError.missing }
    let region = CGRect(
      x: area.minX, y: primary.frame.maxY - area.maxY, width: area.width, height: area.height)
    guard frame.insetBy(dx: -1, dy: -1).contains(region) else { throw ScrollTargetError.outside }
    return ScrollTarget(id: id, application: app)
  }
}

private final class ScrollFrames: NSObject, SCStreamOutput, SCStreamDelegate {
  let (frames, input) = AsyncThrowingStream<CGImage, Error>.makeStream(
    bufferingPolicy: .bufferingNewest(1))

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    input.finish(throwing: error)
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
      let buffer = sample.imageBuffer
    else { return }
    var image: CGImage?
    guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
      let image
    else {
      input.finish(throwing: CaptureError.render)
      return
    }
    input.yield(image)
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
  private let overlay: ScrollOverlay
  var progress: ScrollStitcher.Progress? { overlay.progress }
  private var task: Task<Void, Never>?
  var onFinish: (Result<CGImage, Error>?) -> Void = { _ in }

  init(area: CGRect, screen: CGRect, target: ScrollTarget? = nil) {
    self.target = target
    center = CGPoint(x: area.midX, y: area.midY)
    overlay = ScrollOverlay(area: area, screen: screen)
    overlay.onDone = { [weak self] in self?.complete() }
    overlay.onCancel = { [weak self] in self?.onFinish(nil) }
  }

  private func checkFocus() throws {
    try Task.checkCancellation()
    guard let target else { return }
    guard NSWorkspace.shared.frontmostApplication == target.application else {
      throw ScrollTargetError.switched
    }
    if overlay.windowBelow(at: center) != target.id {
      throw ScrollTargetError.changed
    }
  }

  private func handOff() async throws {
    try Task.checkCancellation()
    guard let target = target?.application, target != .current else { return }
    let workspace = NSWorkspace.shared
    if workspace.frontmostApplication == .current {
      NSApp.yieldActivation(to: target)
      guard target.activate() else { throw ScrollTargetError.inactive }
      let deadline = ContinuousClock.now + .seconds(1)
      while workspace.frontmostApplication == .current || workspace.frontmostApplication == nil {
        guard ContinuousClock.now < deadline else { throw ScrollTargetError.inactive }
        try await Task.sleep(for: .milliseconds(16))
      }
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

  func start(display: Display, rect: CGRect, source: Source? = nil) {
    overlay.show()
    task = Task {
      do {
        guard rect.height <= CGFloat(ScrollStitcher.maximumHeight),
          rect.width * rect.height <= CGFloat(Clip.maximumPixels)
        else {
          throw ClipboardError.tooLarge
        }
        try await handOff()
        let (filter, config) = try await (source ?? applicationSource)(display, rect)
        try checkFocus()
        config.showsCursor = false
        config.colorSpaceName = CGColorSpace.sRGB
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 15)
        config.queueDepth = 3
        let stream = SCStream(filter: filter, configuration: config, delegate: feed)
        try stream.addStreamOutput(
          feed, type: .screen, sampleHandlerQueue: DispatchQueue(label: "PinKit.scroll"))
        try await stream.startCapture()
        do {
          for try await image in feed.frames {
            try checkFocus()
            guard image.width == Int(rect.width), image.height == Int(rect.height) else {
              throw CaptureError.displayChanged
            }
            if let progress = try await stitcher.append(image) {
              try Task.checkCancellation()
              overlay.update(progress)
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
    if !overlay.hasFrame {
      onFinish(.failure(error))
    } else {
      feed.input.finish(throwing: error)
    }
  }

  func complete() {
    guard overlay.hasFrame, !overlay.finishing else { return }
    overlay.finishing = true
    feed.input.finish()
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
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    onFinish = { _ in }
    task?.cancel()
    feed.input.finish()
    overlay.close()
  }
}
