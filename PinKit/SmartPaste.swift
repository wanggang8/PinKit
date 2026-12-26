import AppKit
import ApplicationServices
import Carbon.HIToolbox

// The AX references identify controls. No field contents or selected text are read.
struct PasteTarget: Equatable, @unchecked Sendable {
  let window: AXUIElement
  let field: AXUIElement
  let selection: NSRange
  enum Write: Equatable {
    case selection, emptyChromeField
    case shortcut(characterCount: Int)
  }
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

  private static func inWebContent(_ field: AXUIElement) -> Bool {
    var current = field
    let deadline = ContinuousClock.now + .milliseconds(80)
    while ContinuousClock.now < deadline, !Task.isCancelled,
      let parent = element(current, kAXParentAttribute), !CFEqual(parent, current)
    {
      AXUIElementSetMessagingTimeout(parent, 0.08)
      switch attribute(parent, kAXRoleAttribute) as? String {
      case "AXWebArea": return true
      case kAXWindowRole, kAXApplicationRole, kAXToolbarRole, nil: return false
      default: current = parent
      }
    }
    return false
  }

  static func read(pid: pid_t) async -> PasteTarget? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.08)
    guard let source = NSRunningApplication(processIdentifier: pid) else { return nil }
    let chrome = source.bundleIdentifier == "com.google.Chrome"
    let web =
      chrome || source.bundleIdentifier == "com.apple.Safari"
      || source.bundleURL.map {
        FileManager.default.fileExists(
          atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path
        )
      } == true
    // Chromium exposes its accessibility tree on demand.
    if web { _ = attribute(app, kAXRoleAttribute) }
    guard let window = element(app, kAXFocusedWindowAttribute) else { return nil }
    let deadline = ContinuousClock.now + .milliseconds(80)
    var raw: CFTypeRef?
    var result = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &raw)
    while web, result == .noValue, ContinuousClock.now < deadline {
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
        field, kAXSubroleAttribute, allowNoValue: web,
        check: { value in
          guard let subrole = value as? String else { return false }
          return subrole != kAXSecureTextFieldSubrole
        }),
      optionalAttribute(
        field, "AXProtectedContent", allowNoValue: web, check: { $0 as? Bool == false }),
      optionalAttribute(field, "AXEditable", allowNoValue: web, check: { $0 as? Bool == true }),
      AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable)
        == .success,
      writable.boolValue,
      let value = attribute(field, kAXSelectedTextRangeAttribute),
      CFGetTypeID(value) == AXValueGetTypeID(),
      AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0
    else { return nil }
    let write: Write
    if web {
      guard role == kAXTextFieldRole || role == kAXTextAreaRole, inWebContent(field),
        let length = attribute(field, kAXNumberOfCharactersAttribute) as? Int,
        range.location <= length, range.length <= length - range.location,
        AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &writable) == .success,
        writable.boolValue
      else { return nil }
      write = chrome && length == 0 ? .emptyChromeField : .shortcut(characterCount: length)
    } else {
      write = .selection
    }
    return PasteTarget(
      window: window, field: field,
      selection: NSRange(location: range.location, length: range.length), write: write)
  }

  @MainActor func insert(_ text: String) -> AXError {
    switch write {
    case .shortcut: return .illegalArgument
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

  @Published var webPaste: Bool {
    didSet {
      guard oldValue != webPaste else { return }
      invalidate()
      defaults.set(webPaste, forKey: "webPaste")
    }
  }

  init(defaults: UserDefaults) {
    self.defaults = defaults
    enabled = defaults.bool(forKey: "smartPaste")
    webPaste = defaults.bool(forKey: "webPaste")
  }

  var frontmost = Application.active
  var trusted = { AXIsProcessTrusted() }
  var allowsTarget: (String) -> Bool = PrivacyPane.allowsControl
  var canPost = { CGPreflightPostEventAccess() }
  var postPaste: @MainActor (pid_t) -> Bool = PasteShortcut.post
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
    case unavailable, permission, target, webDisabled, eventsDenied
    var hint: String {
      switch self {
      case .unavailable: tr("仅复制 · 未确认可写的输入框")
      case .permission: tr("仅复制 · 请在设置中授权智能粘贴")
      case .target: tr("仅复制 · 尚未授权控制原应用")
      case .webDisabled: tr("仅复制 · 可在设置中开启网页兼容粘贴")
      case .eventsDenied: tr("仅复制 · 系统未允许发送粘贴快捷键")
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

  func prepare(for app: Application, onCopyOnly: (CopyReason) -> Void = { _ in }) async
    -> Destination?
  {
    let revision = generation
    guard copyReason(for: app) == nil,
      let field = await inspect(app.pid), !Task.isCancelled,
      revision == generation, copyReason(for: app) == nil
    else { return nil }
    if case .shortcut = field.write {
      guard webPaste else {
        onCopyOnly(.webDisabled)
        return nil
      }
      guard canPost() else {
        onCopyOnly(.eventsDenied)
        return nil
      }
    }
    return Destination(app: app, field: field, generation: revision)
  }

  enum Outcome { case inserted, requested, copied, cancelled, uncertain }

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
    if case .shortcut = target.field.write {
      guard webPaste, clipboard.board.name == .general, canPost(), valid() else { return .copied }
      return postPaste(target.app.pid) ? .requested : .copied
    }
    switch insert(target.field, text) {
    case .success: return .inserted
    case .cannotComplete: return .uncertain
    default: return .copied
    }
  }
}
