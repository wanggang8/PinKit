import AppKit
@preconcurrency import ScreenCaptureKit

struct Display: Equatable {
  let id: CGDirectDisplayID
  let bounds: CGRect
  let scale: CGFloat

  @MainActor static var connected: [Display] {
    NSScreen.screens.compactMap { screen in
      guard let number = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber else {
        return nil
      }
      return Display(id: number.uint32Value, bounds: screen.frame, scale: screen.backingScaleFactor)
    }
  }
}

struct FrozenDisplay {
  let display: Display
  let image: CGImage
  var windows: [CGRect] = []
  var canRecord = true
}

enum CaptureError: LocalizedError {
  case permission, displayChanged, missingApplication, render, clipboard

  var errorDescription: String? {
    switch self {
    case .permission: tr("请允许拾屏录制屏幕，授权后退出并重新打开拾屏。")
    case .displayChanged: tr("显示器配置发生变化，请重新截图。")
    case .missingApplication: tr("无法从截图中排除拾屏窗口，请关闭拾屏窗口后重试。")
    case .render: tr("无法生成图像，请调整选区后重试。")
    case .clipboard: tr("复制失败，剪贴板可能已清空。可以重新复制或保存图片。")
    }
  }
}

enum PrivacyPane: String {
  case screen = "Privacy_ScreenCapture"
  case appControl = "Privacy_Accessibility"

  static func allowsControl(of id: String) -> Bool {
    #if compiler(>=6.4)
      if #available(macOS 27.3, *) {
        return AXIsProcessTrustedWithOptions(
          [kAXTrustedCheckOptionTargetBundleIdentifier: id] as CFDictionary)
      }
    #endif
    return true
  }

  static var granular: Bool {
    if #available(macOS 27.3, *) { return true }
    return false
  }

  var name: String {
    switch self {
    case .screen: return Self.granular ? tr("录屏与系统录音") : tr("录屏权限")
    case .appControl: return Self.granular ? tr("系统与App保护覆盖") : tr("辅助功能")
    }
  }

  var url: URL {
    URL(string: "x-apple.systempreferences:com.apple.preference.security?" + rawValue)!
  }

  @MainActor func open() -> Bool { NSWorkspace.shared.open(url) }
}

@MainActor
final class ScreenCapture {
  private var requested = false

  func authorize(preflight: () -> Bool, request: () -> Bool) throws {
    if !preflight() {
      guard !requested else { throw CaptureError.permission }
      // The system prompt can still be on screen when the request returns false.
      requested = true
      guard request() else { throw CaptureError.permission }
    }
    requested = false
  }

  func freeze() async throws -> [FrozenDisplay] {
    try authorize(preflight: CGPreflightScreenCaptureAccess, request: CGRequestScreenCaptureAccess)
    let screens = Display.connected
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    let ownApps = content.applications.filter {
      $0.processID == ProcessInfo.processInfo.processIdentifier
    }
    if ownApps.isEmpty
      && NSApp.windows.contains(where: { $0.isVisible && $0.isOnActiveSpace && $0.canBecomeKey })
    {
      throw CaptureError.missingApplication
    }
    let windows = content.windows.compactMap { window -> CGRect? in
      guard window.isOnScreen, window.windowLayer == 0,
        let owner = window.owningApplication,
        owner.processID != ProcessInfo.processInfo.processIdentifier
      else { return nil }
      return window.frame
    }
    var frames: [FrozenDisplay] = []
    for screen in screens {
      try Task.checkCancellation()
      guard let display = content.displays.first(where: { $0.displayID == screen.id }) else {
        throw CaptureError.displayChanged
      }
      let filter = SCContentFilter(
        display: display, excludingApplications: ownApps, exceptingWindows: [])
      if #available(macOS 14.2, *) { filter.includeMenuBar = true }
      let config = SCStreamConfiguration()
      config.captureResolution = .best
      config.width = Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded())
      config.height = Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded())
      guard config.width > 0 && config.height > 0 else { throw CaptureError.displayChanged }
      config.showsCursor = false
      config.colorSpaceName = CGColorSpace.sRGB
      let image = try await SCScreenshotManager.captureImage(
        contentFilter: filter, configuration: config)
      let regions = FrozenDisplay.regions(
        windows, screen: CGDisplayBounds(screen.id),
        pixels: CGSize(width: image.width, height: image.height))
      frames.append(FrozenDisplay(display: screen, image: image, windows: regions))
    }
    guard !frames.isEmpty, screens == Display.connected else { throw CaptureError.displayChanged }
    return frames
  }
}
