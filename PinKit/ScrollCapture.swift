import AppKit
@preconcurrency import ScreenCaptureKit
import VideoToolbox

private struct ScrollTargetUnavailable: LocalizedError {
  var errorDescription: String? { tr("请切回要滚动的应用，再开始滚动截图。") }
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
    guard let target, target != .current, !target.isTerminated else {
      throw ScrollTargetUnavailable()
    }
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    guard let screen = content.displays.first(where: { $0.displayID == display.id }),
      Display.connected.contains(display)
    else { throw CaptureError.displayChanged }
    guard
      let window = content.windows.first(where: {
        Int($0.windowID) == windowID && $0.owningApplication?.processID == target.processIdentifier
      })
    else { throw ScrollTargetUnavailable() }
    let filter = SCContentFilter(display: screen, including: [window])
    let config = SCStreamConfiguration()
    config.sourceRect = Self.sourceRect(pixels: rect, scale: CGFloat(filter.pointPixelScale))
    let region = config.sourceRect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
    guard window.frame.insetBy(dx: -1, dy: -1).contains(region) else {
      throw ScrollTargetUnavailable()
    }
    config.width = Int(rect.width)
    config.height = Int(rect.height)
    return (filter, config)
  }

  static func sourceRect(pixels: CGRect, scale: CGFloat) -> CGRect {
    // Both coordinates are display-local and top-down, including on secondary screens.
    pixels.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
  }

  private let target: NSRunningApplication?
  private let center: CGPoint
  private var windowID: Int?
  private let feed = ScrollFrames()
  private let stitcher = ScrollStitcher()
  private let overlay: ScrollOverlay
  var progress: ScrollStitcher.Progress? { overlay.progress }
  private var task: Task<Void, Never>?
  var onFinish: (Result<CGImage, Error>?) -> Void = { _ in }

  init(area: CGRect, screen: CGRect, target: NSRunningApplication? = nil) {
    self.target = target
    center = CGPoint(x: area.midX, y: area.midY)
    overlay = ScrollOverlay(area: area, screen: screen)
    overlay.onDone = { [weak self] in self?.complete() }
    overlay.onCancel = { [weak self] in self?.onFinish(nil) }
  }

  private func checkFocus() throws {
    try Task.checkCancellation()
    if let target, NSWorkspace.shared.frontmostApplication != target { throw CancellationError() }
    if let windowID, NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) != windowID {
      throw ScrollTargetUnavailable()
    }
  }

  private func handOff() async throws {
    try Task.checkCancellation()
    guard let target, target != .current else { return }
    let workspace = NSWorkspace.shared
    if workspace.frontmostApplication == .current {
      NSApp.yieldActivation(to: target)
      guard target.activate() else { throw ScrollTargetUnavailable() }
      let deadline = ContinuousClock.now + .seconds(1)
      while workspace.frontmostApplication == .current || workspace.frontmostApplication == nil {
        guard ContinuousClock.now < deadline else { throw ScrollTargetUnavailable() }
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
      app == target
    else { return }
    interrupt(CancellationError())
  }

  func start(display: Display, rect: CGRect, source: Source? = nil) {
    if source == nil {
      windowID = NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0)
    }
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
      onFinish(nil)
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
