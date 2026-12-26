import AppKit

enum ScrollWheelError: Error { case permission, blocked, covered }

@MainActor enum ScrollWheel {
  static func post(
    to target: ScrollTarget, at center: CGPoint, distance: CGFloat, direction: ScrollDirection
  ) throws {
    guard let bundleID = target.application.bundleIdentifier else { throw ScrollWheelError.blocked }
    guard CGPreflightPostEventAccess(), PrivacyPane.allowsControl(of: bundleID)
    else { throw ScrollWheelError.permission }
    guard let top = NSScreen.screens.first?.frame.maxY,
      let step = Int32(exactly: distance.rounded()), step > 0,
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
        wheel1: -step * Int32(direction.rawValue), wheel2: 0, wheel3: 0)
    else { throw ScrollWheelError.blocked }
    event.flags = []
    event.location = CGPoint(x: center.x, y: top - center.y)
    try Task.checkCancellation()
    guard target.application != .current,
      !CGEventSource.buttonState(.combinedSessionState, button: .left)
    else { throw ScrollWheelError.blocked }
    try target.validate(
      windowAtCenter: NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0))
    event.post(tap: .cgSessionEventTap)
  }
}
