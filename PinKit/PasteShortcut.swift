import AppKit
import Carbon.HIToolbox

@MainActor
enum PasteShortcut {
  static func post(to pid: pid_t) -> Bool {
    guard let key = keyCode(),
      let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      !IsSecureEventInputEnabled()
    else { return false }
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.postToPid(pid)
    up.postToPid(pid)
    return true
  }

  static func keyCode() -> CGKeyCode? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData),
      let bytes = CFDataGetBytePtr(Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue())
    else { return nil }
    return withExtendedLifetime(source) {
      let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
      let keyboard = UInt32(LMGetKbdType())
      for code: CGKeyCode in 0..<128 {
        var dead: UInt32 = 0
        var length = 0
        var value: UniChar = 0
        let status = UCKeyTranslate(
          layout, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), keyboard,
          OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 1, &length, &value)
        if status == noErr, length == 1, value == 118 || value == 86 { return code }
      }
      return nil
    }
  }
}
