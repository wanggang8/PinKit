import AppKit

extension NSWindow.Level {
  static let pinKitCapture = Self(rawValue: NSWindow.Level.statusBar.rawValue + 1)
  static let pinKitReference = Self(rawValue: NSWindow.Level.floating.rawValue + 1)
  static let pinKitCaptureReference = Self(rawValue: pinKitCapture.rawValue + 1)

  @MainActor static var pinKitDialog: Self {
    // Sheets, permission errors and save panels must stay reachable over a frozen display.
    if NSApp?.windows.contains(where: { $0.isVisible && $0.level == .pinKitCapture }) == true {
      return Self(rawValue: pinKitCaptureReference.rawValue + 1)
    }
    return .modalPanel
  }
}
