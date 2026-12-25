import AppKit
import Carbon.HIToolbox

enum Command: String, CaseIterable {
  case capture, scroll, pin, history, ocr, color, json

  var preferenceKey: String { rawValue + "Key" }

  var defaultShortcut: Shortcut? {
    get throws {
      switch self {
      case .capture: try Shortcut(code: UInt16(kVK_ANSI_2), flags: [.command, .shift], key: "2")
      case .history: try Shortcut(code: UInt16(kVK_ANSI_1), flags: [.command, .shift], key: "1")
      default: nil
      }
    }
  }

  var name: String {
    switch self {
    case .capture: tr("区域截图")
    case .scroll: tr("滚动截图")
    case .pin: tr("贴图")
    case .history: tr("历史")
    case .ocr: tr("识别文字")
    case .color: tr("屏幕取色")
    case .json: tr("格式化 JSON")
    }
  }

  var symbol: String {
    switch self {
    case .capture: "viewfinder"
    case .scroll: "arrow.up.and.down.square"
    case .pin: "pin"
    case .history: "clock.arrow.circlepath"
    case .ocr: "text.viewfinder"
    case .color: "eyedropper"
    case .json: "curlybraces"
    }
  }
}

struct Shortcut: Codable, Equatable {
  let code: UInt32
  let modifiers: UInt32
  private let storedLabel: String
  private enum CodingKeys: String, CodingKey {
    case code, modifiers
    case storedLabel = "label"
  }
  var label: String {
    storedLabel.replacingOccurrences(of: "空格", with: tr("空格"))
  }

  var isSystemShortcut: Bool {
    var entries: Unmanaged<CFArray>?
    guard CopySymbolicHotKeys(&entries) == noErr,
      let keys = entries?.takeRetainedValue() as? [[String: Any]]
    else { return false }
    return keys.contains { entry in
      entry[kHISymbolicHotKeyEnabled as String] as? Bool == true
        && entry[kHISymbolicHotKeyCode as String] as? UInt32 == code
        && entry[kHISymbolicHotKeyModifiers as String] as? UInt32 == modifiers
    }
  }

  init(code: UInt16, flags: NSEvent.ModifierFlags, key: String) throws {
    let key = key.uppercased()
    let command = flags.contains(.command)
    let option = flags.contains(.option)
    let control = flags.contains(.control)
    let shift = flags.contains(.shift)
    guard command || option || control, key.count == 1,
      "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ".contains(key)
    else {
      throw ShortcutError.invalid
    }
    guard !(command && !option && !control && "ACSVXZ ".contains(key)) else {
      throw ShortcutError.reserved
    }
    self.code = UInt32(code)
    modifiers = UInt32(
      (command ? cmdKey : 0) | (option ? optionKey : 0)
        | (control ? controlKey : 0) | (shift ? shiftKey : 0))
    storedLabel =
      (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "")
      + (command ? "⌘" : "") + (key == " " ? "空格" : key)
  }
}

enum ShortcutError: LocalizedError {
  case invalid, reserved, systemShortcut
  case system(OSStatus)

  var errorDescription: String? {
    switch self {
    case .invalid: tr("请用 ⌘、⌥ 或 ⌃ 搭配字母、数字或空格。")
    case .systemShortcut: tr("系统快捷键已使用这个组合，请换一个或在系统设置中更改。")
    case .reserved: tr("请避开常用编辑键和系统搜索快捷键。")
    case .system(let code) where code == eventHotKeyExistsErr: tr("组合键已被占用，请换一个。")
    case .system(let code): tr("系统无法更新快捷键（错误 %d）。", code)
    }
  }
}

@MainActor
final class GlobalShortcut {
  private struct Registration {
    let value: Shortcut
    let token: EventHotKeyRef
    let id: UInt32
  }
  private var registrations: [Command: Registration] = [:]
  private var handler: EventHandlerRef?
  private var currentID: UInt32 = 0
  private var down: Set<UInt32> = []
  var onPress: ((Command) -> Void)?

  func active(_ command: Command) -> Shortcut? { registrations[command]?.value }

  private func listen() throws {
    guard handler == nil else { return }
    var types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
    }
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, pointer in
        guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
        var key = EventHotKeyID()
        let result = GetEventParameter(
          event, EventParamName(kEventParamDirectObject),
          EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
        guard result == noErr, key.signature == 0x5049_4E4B else {
          return OSStatus(eventNotHandledErr)
        }
        let owner = Unmanaged<GlobalShortcut>.fromOpaque(pointer).takeUnretainedValue()
        let pressed = GetEventKind(event) == kEventHotKeyPressed
        let id = key.id
        MainActor.assumeIsolated { owner.handle(id: id, pressed: pressed) }
        return noErr
      }, 2, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
    guard status == noErr else { throw ShortcutError.system(status) }
  }

  private func handle(id: UInt32, pressed: Bool) {
    guard let command = registrations.first(where: { $0.value.id == id })?.key else { return }
    if pressed {
      if down.insert(id).inserted { onPress?(command) }
    } else {
      down.remove(id)
    }
  }

  func set(_ value: Shortcut?, for command: Command) throws {
    let old = registrations[command]
    guard old?.value != value else { return }
    var next: Registration?
    if let value {
      if registrations.values.contains(where: {
        $0.value.code == value.code && $0.value.modifiers == value.modifiers
      }) {
        throw ShortcutError.system(OSStatus(eventHotKeyExistsErr))
      }
      try listen()
      currentID &+= 1
      let key = EventHotKeyID(signature: 0x5049_4E4B, id: currentID)
      var token: EventHotKeyRef?
      let status = RegisterEventHotKey(
        value.code, value.modifiers, key,
        GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &token)
      guard status == noErr, let token else { throw ShortcutError.system(status) }
      next = Registration(value: value, token: token, id: key.id)
    }
    if let old {
      let status = UnregisterEventHotKey(old.token)
      if status != noErr {
        if let next { UnregisterEventHotKey(next.token) }
        throw ShortcutError.system(status)
      }
      down.remove(old.id)
    }
    registrations[command] = next
  }

  func stop() {
    for item in registrations.values { UnregisterEventHotKey(item.token) }
    if let handler { RemoveEventHandler(handler) }
    registrations.removeAll()
    down.removeAll()
    handler = nil
  }
}
