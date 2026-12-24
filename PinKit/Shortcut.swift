import AppKit
import Carbon.HIToolbox

enum Command: String, CaseIterable {
  case capture, pin, history, ocr, color, json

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
    case .capture: "区域截图"
    case .pin: "贴图"
    case .history: "历史"
    case .ocr: "识别文字"
    case .color: "屏幕取色"
    case .json: "格式化 JSON"
    }
  }

  var symbol: String {
    switch self {
    case .capture: "viewfinder"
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
  let label: String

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
    label =
      (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "")
      + (command ? "⌘" : "") + (key == " " ? "空格" : key)
  }
}

enum ShortcutError: LocalizedError {
  case invalid, reserved
  case system(OSStatus)

  var errorDescription: String? {
    switch self {
    case .invalid: "请用 ⌘、⌥ 或 ⌃ 搭配字母、数字或空格。"
    case .reserved: "请避开常用编辑键和系统搜索快捷键。"
    case .system(let code) where code == eventHotKeyExistsErr: "组合键已被占用，请换一个。"
    case .system(let code): "系统无法更新快捷键（错误 \(code)）。"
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
