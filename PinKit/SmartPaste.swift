import AppKit
import ApplicationServices
import Carbon.HIToolbox

// The AX references identify controls. No field contents or selected text are read.
struct PasteTarget: Equatable, @unchecked Sendable {
  let window: AXUIElement
  let field: AXUIElement
  let selection: NSRange

  static func == (lhs: Self, rhs: Self) -> Bool {
    CFEqual(lhs.window, rhs.window) && CFEqual(lhs.field, rhs.field)
      && lhs.selection == rhs.selection
  }

  private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else {
      return nil
    }
    return value
  }

  private static func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = attribute(parent, key), CFGetTypeID(value) == AXUIElementGetTypeID() else {
      return nil
    }
    return (value as! AXUIElement)
  }

  private static func optionalAttribute(
    _ field: AXUIElement, _ key: String, allowMissing: Bool = true, check: (CFTypeRef) -> Bool
  )
    -> Bool
  {
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(field, key as CFString, &value)
    if result == .attributeUnsupported { return allowMissing }
    guard result == .success, let value else { return false }
    return check(value)
  }

  static func read(pid: pid_t) -> PasteTarget? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.08)
    guard let field = element(app, kAXFocusedUIElementAttribute),
      let window = element(app, kAXFocusedWindowAttribute)
    else { return nil }
    AXUIElementSetMessagingTimeout(field, 0.08)
    var owner: pid_t = 0
    var writable = DarwinBoolean(false)
    var range = CFRange()
    guard AXUIElementGetPid(field, &owner) == .success, owner == pid,
      let fieldWindow = element(field, kAXWindowAttribute), CFEqual(fieldWindow, window),
      let role = attribute(field, kAXRoleAttribute) as? String,
      [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
      optionalAttribute(
        field, kAXEnabledAttribute, allowMissing: role == kAXTextAreaRole,
        check: { $0 as? Bool == true }),
      attribute(field, kAXFocusedAttribute) as? Bool == true,
      optionalAttribute(
        field, kAXSubroleAttribute,
        check: { value in
          guard let subrole = value as? String else { return false }
          return subrole != kAXSecureTextFieldSubrole
        }),
      optionalAttribute(field, "AXProtectedContent", check: { $0 as? Bool == false }),
      optionalAttribute(field, "AXEditable", check: { $0 as? Bool == true }),
      AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable)
        == .success,
      writable.boolValue,
      let value = attribute(field, kAXSelectedTextRangeAttribute),
      CFGetTypeID(value) == AXValueGetTypeID(),
      AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0
    else { return nil }
    return PasteTarget(
      window: window, field: field,
      selection: NSRange(location: range.location, length: range.length))
  }

  @MainActor func insert(_ text: String) -> AXError {
    AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
  }
}

@MainActor
final class SmartPaste: ObservableObject {
  struct Application: Equatable {
    let pid: pid_t
    let bundleID: String

    static func active() -> Self? {
      guard let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated,
        let id = app.bundleIdentifier
      else { return nil }
      return Application(pid: app.processIdentifier, bundleID: id)
    }
  }

  struct Destination {
    let app: Application
    let field: PasteTarget
    let generation: UInt64
  }

  private let defaults: UserDefaults
  private var generation: UInt64 = 0
  @Published var enabled: Bool {
    didSet {
      guard oldValue != enabled else { return }
      invalidate()
      defaults.set(enabled, forKey: "smartPaste")
    }
  }

  init(defaults: UserDefaults) {
    self.defaults = defaults
    enabled = defaults.bool(forKey: "smartPaste")
  }

  var frontmost = Application.active
  var trusted = { AXIsProcessTrusted() }
  var allowsTarget: (String) -> Bool = { id in
    #if compiler(>=6.4)
      if #available(macOS 27.3, *) {
        return AXIsProcessTrustedWithOptions(
          [kAXTrustedCheckOptionTargetBundleIdentifier: id] as CFDictionary)
      }
    #endif
    return true
  }
  var secureInput = { IsSecureEventInputEnabled() }
  var inspect: (pid_t) async -> PasteTarget? = { pid in
    await Task.detached(priority: .userInitiated) { PasteTarget.read(pid: pid) }.value
  }
  var insert: (PasteTarget, String) -> AXError = { $0.insert($1) }

  func invalidate() { generation &+= 1 }

  static func supports(_ id: String) -> Bool {
    let blocked = [
      "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
      "dev.warp.warp-stable", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
      "co.zeit.hyper", "com.apple.keychainaccess", "com.apple.passwords",
    ]
    return !id.isEmpty && !blocked.contains(id.lowercased())
  }

  private func eligible(_ app: Application) -> Bool {
    enabled && app.pid != ProcessInfo.processInfo.processIdentifier && app == frontmost()
      && Self.supports(app.bundleID) && trusted() && !secureInput() && allowsTarget(app.bundleID)
  }

  func prepare(for app: Application) async -> Destination? {
    let revision = generation
    guard eligible(app),
      let field = await inspect(app.pid), !Task.isCancelled,
      revision == generation, eligible(app)
    else { return nil }
    return Destination(app: app, field: field, generation: revision)
  }

  enum Outcome { case inserted, copied, cancelled, uncertain }

  func deliver(_ text: String, to target: Destination, clipboard: Clipboard, change: Int) async
    -> Outcome
  {
    func valid() -> Bool {
      !Task.isCancelled && target.generation == generation
        && change == clipboard.board.changeCount && change == clipboard.ownChange
    }
    guard valid() else { return .cancelled }
    guard eligible(target.app) else { return .copied }
    let current = await inspect(target.app.pid)
    guard valid() else { return .cancelled }
    guard eligible(target.app), current == target.field else { return .copied }
    // Bind the only write to the original control, never to the session-wide keyboard.
    switch insert(target.field, text) {
    case .success: return .inserted
    case .cannotComplete: return .uncertain
    default: return .copied
    }
  }
}
