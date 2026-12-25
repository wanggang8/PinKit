import AppKit
import ApplicationServices
import Carbon.HIToolbox

// The AX references identify controls. No field contents or selected text are read.
struct PasteTarget: Equatable, @unchecked Sendable {
  let window: AXUIElement
  let field: AXUIElement
  let selection: NSRange
  enum Write { case selection, emptyChromeField }
  var write: Write = .selection

  static func == (lhs: Self, rhs: Self) -> Bool {
    CFEqual(lhs.window, rhs.window) && CFEqual(lhs.field, rhs.field)
      && lhs.selection == rhs.selection && lhs.write == rhs.write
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
    _ field: AXUIElement, _ key: String, allowMissing: Bool = true, allowNoValue: Bool = false,
    check: (CFTypeRef) -> Bool
  )
    -> Bool
  {
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(field, key as CFString, &value)
    if result == .attributeUnsupported || (result == .noValue && allowNoValue) {
      return allowMissing
    }
    guard result == .success, let value else { return false }
    return check(value)
  }

  static func read(pid: pid_t) async -> PasteTarget? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.08)
    let chrome =
      NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.google.Chrome"
    // Reading Chrome's application role starts its accessibility tree on demand.
    if chrome { _ = attribute(app, kAXRoleAttribute) }
    guard let window = element(app, kAXFocusedWindowAttribute) else { return nil }
    let deadline = ContinuousClock.now + .milliseconds(80)
    var raw: CFTypeRef?
    var result = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &raw)
    while chrome, result == .noValue, ContinuousClock.now < deadline {
      do { try await Task.sleep(for: .milliseconds(10)) } catch { return nil }
      result = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &raw)
    }
    guard result == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
      return nil
    }
    var field = raw as! AXUIElement
    AXUIElementSetMessagingTimeout(field, 0.08)
    if attribute(field, kAXRoleAttribute) as? String == "AXWebArea" {
      guard let focused = element(field, kAXFocusedUIElementAttribute),
        !CFEqual(focused, field)
      else { return nil }
      field = focused
      AXUIElementSetMessagingTimeout(field, 0.08)
    }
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
        field, kAXSubroleAttribute, allowNoValue: chrome,
        check: { value in
          guard let subrole = value as? String else { return false }
          return subrole != kAXSecureTextFieldSubrole
        }),
      optionalAttribute(
        field, "AXProtectedContent", allowNoValue: chrome, check: { $0 as? Bool == false }),
      optionalAttribute(field, "AXEditable", allowNoValue: chrome, check: { $0 as? Bool == true }),
      AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable)
        == .success,
      writable.boolValue,
      let value = attribute(field, kAXSelectedTextRangeAttribute),
      CFGetTypeID(value) == AXValueGetTypeID(),
      AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0
    else { return nil }
    if chrome {
      guard role == kAXTextFieldRole || role == kAXTextAreaRole,
        range.location == 0, range.length == 0,
        attribute(field, kAXNumberOfCharactersAttribute) as? Int == 0,
        AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &writable) == .success,
        writable.boolValue
      else { return nil }
    }
    return PasteTarget(
      window: window, field: field,
      selection: NSRange(location: range.location, length: range.length),
      write: chrome ? .emptyChromeField : .selection)
  }

  @MainActor func insert(_ text: String) -> AXError {
    switch write {
    case .selection:
      return AXUIElementSetAttributeValue(
        field, kAXSelectedTextAttribute as CFString, text as CFString)
    case .emptyChromeField:
      // Chrome may report success for AXSelectedText without changing the page.
      guard Self.attribute(field, kAXFocusedAttribute) as? Bool == true,
        Self.attribute(field, kAXNumberOfCharactersAttribute) as? Int == 0
      else { return .failure }
      return AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString)
    }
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
    await Task.detached(priority: .userInitiated) { await PasteTarget.read(pid: pid) }.value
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

  enum CopyReason {
    case unavailable, permission, target
    var hint: String {
      switch self {
      case .unavailable: tr("仅复制 · 未确认可写的输入框")
      case .permission: tr("仅复制 · 请在设置中授权智能粘贴")
      case .target: tr("仅复制 · 尚未授权控制原应用")
      }
    }
  }

  func copyReason(for app: Application) -> CopyReason? {
    guard enabled, app.pid != ProcessInfo.processInfo.processIdentifier,
      app == frontmost(), Self.supports(app.bundleID), !secureInput()
    else { return .unavailable }
    guard trusted() else { return .permission }
    return allowsTarget(app.bundleID) ? nil : .target
  }

  func prepare(for app: Application) async -> Destination? {
    let revision = generation
    guard copyReason(for: app) == nil,
      let field = await inspect(app.pid), !Task.isCancelled,
      revision == generation, copyReason(for: app) == nil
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
    guard copyReason(for: target.app) == nil else { return .copied }
    let current = await inspect(target.app.pid)
    guard valid() else { return .cancelled }
    guard copyReason(for: target.app) == nil, current == target.field else { return .copied }
    // Bind the only write to the original control, never to the session-wide keyboard.
    switch insert(target.field, text) {
    case .success: return .inserted
    case .cannotComplete: return .uncertain
    default: return .copied
    }
  }
}
