import AppKit
@preconcurrency import ScreenCaptureKit
import VideoToolbox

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

  static func source(display: Display, rect: CGRect) async throws -> (
    SCContentFilter, SCStreamConfiguration
  ) {
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    guard let screen = content.displays.first(where: { $0.displayID == display.id }),
      Display.connected.contains(display)
    else { throw CaptureError.displayChanged }
    let own = content.applications.filter {
      $0.processID == ProcessInfo.processInfo.processIdentifier
    }
    guard !own.isEmpty else { throw CaptureError.missingApplication }
    let filter = SCContentFilter(display: screen, excludingApplications: own, exceptingWindows: [])
    if #available(macOS 14.2, *) { filter.includeMenuBar = true }
    let config = SCStreamConfiguration()
    config.sourceRect = sourceRect(pixels: rect, scale: CGFloat(filter.pointPixelScale))
    config.width = Int(rect.width)
    config.height = Int(rect.height)
    return (filter, config)
  }

  static func sourceRect(pixels: CGRect, scale: CGFloat) -> CGRect {
    // Both coordinates are display-local and top-down, including on secondary screens.
    pixels.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
  }

  private let feed = ScrollFrames()
  private let stitcher = ScrollStitcher()
  private let overlay: ScrollOverlay
  var progress: ScrollStitcher.Progress? { overlay.progress }
  private var task: Task<Void, Never>?
  var onFinish: (Result<CGImage, Error>?) -> Void = { _ in }

  init(area: CGRect, screen: CGRect) {
    overlay = ScrollOverlay(area: area, screen: screen)
    overlay.onDone = { [weak self] in self?.complete() }
    overlay.onCancel = { [weak self] in self?.onFinish(nil) }
  }

  func start(display: Display, rect: CGRect, source: @escaping Source) {
    overlay.show()
    task = Task {
      do {
        guard rect.height <= CGFloat(ScrollStitcher.maximumHeight),
          rect.width * rect.height <= CGFloat(Clip.maximumPixels)
        else {
          throw ClipboardError.tooLarge
        }
        let (filter, config) = try await source(display, rect)
        try Task.checkCancellation()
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
            try Task.checkCancellation()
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
          onFinish(.failure(error))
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
    onFinish = { _ in }
    task?.cancel()
    feed.input.finish()
    overlay.close()
  }
}
