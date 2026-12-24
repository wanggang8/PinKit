import Carbon.HIToolbox
import SwiftUI

@MainActor
final class Preferences: ObservableObject {
  private let defaults: UserDefaults
  let shortcut = GlobalShortcut()
  let history: HistoryService
  @Published private(set) var bindings: [Command: Shortcut] = [:]
  @Published var quick: Bool {
    didSet { defaults.set(quick, forKey: "quickCopy") }
  }
  @Published var historyVisible = false
  @Published var recording: Command? {
    didSet { if recording != oldValue { message = nil } }
  }
  @Published var message: String?

  init(
    defaults: UserDefaults = .standard, clipboard: Clipboard = Clipboard(),
    store: HistoryStore? = nil
  ) {
    let url = URL.applicationSupportDirectory.appending(path: "PinKit/history.sqlite")
    history = HistoryService(
      defaults: defaults, clipboard: clipboard, store: store ?? HistoryStore(url: url))
    self.defaults = defaults
    quick = defaults.bool(forKey: "quickCopy")
    loadBindings()
  }

  private func loadBindings() {
    for command in Command.allCases {
      do {
        if let data = defaults.data(forKey: command.preferenceKey) {
          bindings[command] = try JSONDecoder().decode(Shortcut.self, from: data)
        } else if !defaults.bool(forKey: command.preferenceKey + "Disabled") {
          bindings[command] = try command.defaultShortcut
        }
      } catch { message = command.name + "快捷键未生效。" + error.localizedDescription }
    }
  }

  func registerShortcuts() {
    // Existing custom shortcuts take precedence over newly introduced defaults.
    let custom = Set(Command.allCases.filter { defaults.data(forKey: $0.preferenceKey) != nil })
    let ordered =
      Command.allCases.filter { custom.contains($0) }
      + Command.allCases.filter { !custom.contains($0) }
    var conflicts: [String] = []
    for command in ordered {
      guard let key = bindings[command] else { continue }
      do { try shortcut.set(key, for: command) } catch {
        conflicts.append(command.name + "快捷键未生效。" + error.localizedDescription)
      }
    }
    if !conflicts.isEmpty { message = conflicts.joined(separator: "\n") }
  }

  func update(_ value: Shortcut?, for command: Command) {
    do {
      let data = try value.map { try JSONEncoder().encode($0) }
      try shortcut.set(value, for: command)
      defaults.set(data, forKey: command.preferenceKey)
      defaults.set(value == nil, forKey: command.preferenceKey + "Disabled")
      bindings[command] = value
      message = nil
      recording = nil
    } catch { message = command.name + "：" + error.localizedDescription }
  }

  func toggleRecording(_ command: Command) {
    recording = recording == command ? nil : command
  }

  func restoreDefaults() {
    quick = false
    history.policy = HistoryPolicy()
    recording = nil
    message = nil
    for command in Command.allCases {
      do { try shortcut.set(nil, for: command) } catch {
        message = command.name + "：" + error.localizedDescription
        return
      }
      bindings[command] = nil
      defaults.removeObject(forKey: command.preferenceKey)
      defaults.removeObject(forKey: command.preferenceKey + "Disabled")
    }
    loadBindings()
    registerShortcuts()
  }

  func receive(_ event: NSEvent) {
    guard let command = recording else { return }
    switch Int(event.keyCode) {
    case kVK_Escape: recording = nil
    case kVK_Delete, kVK_ForwardDelete: update(nil, for: command)
    default:
      do {
        let key = event.characters(byApplyingModifiers: []) ?? ""
        let shortcut = try Shortcut(code: event.keyCode, flags: event.modifierFlags, key: key)
        update(shortcut, for: command)
      } catch { message = error.localizedDescription }
    }
  }
}

struct SettingsView: View {
  @ObservedObject var settings: Preferences
  let close: () -> Void

  var body: some View {
    VStack(spacing: 8) {
      Picker("设置分类", selection: $settings.historyVisible) {
        Text("通用与快捷键").tag(false)
        Text("历史与隐私").tag(true)
      }.labelsHidden().pickerStyle(.segmented).controlSize(.large).frame(width: 290)
        .onChange(of: settings.historyVisible) { _, _ in settings.recording = nil }
      if settings.historyVisible {
        HistorySettings(history: settings.history, close: close)
      } else {
        general
      }
    }.padding(.top, 18).frame(width: 484, height: 464, alignment: .top)
      .background(Color(nsColor: .windowBackgroundColor))
  }
  private var general: some View {
    VStack(alignment: .leading, spacing: 14) {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          VStack(spacing: 3) {
            ForEach(Command.allCases, id: \.self) { command in
              HStack {
                Label(command.name, systemImage: command.symbol)
                Spacer()
                let value = settings.bindings[command]
                if value != nil && settings.shortcut.active(command) == nil {
                  Text("未生效").foregroundStyle(Color.issueText)
                }
                if value == nil, settings.recording == nil,
                  let suggested = try? command.defaultShortcut
                {
                  Button("使用 " + suggested.label) { settings.update(suggested, for: command) }
                }
                let title = settings.recording == command ? "按下组合键" : value?.label ?? "未设置"
                Button {
                  settings.toggleRecording(command)
                } label: {
                  Text(title).lineLimit(1).frame(width: 82)
                }
                .focusable()
                .onKeyPress(.space, phases: .down) { _ in
                  Task { @MainActor in settings.toggleRecording(command) }
                  return .handled
                }
                .accessibilityLabel(command.name + "快捷键，" + title)
                Button {
                  settings.update(nil, for: command)
                } label: {
                  Image(systemName: "xmark.circle").accessibilityLabel("清除" + command.name + "快捷键")
                }.buttonStyle(.plain).disabled(value == nil)
              }.padding(.vertical, 3)
            }
          }.padding(12)
            .background(
              Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
          if let message = settings.message {
            Text(message).foregroundStyle(Color.issueText).font(.callout)
          }
          Text(
            settings.recording != nil
              ? "按新的组合键，Esc 取消，删除键清除。"
              : "点按键位可修改。打开历史不会自动开启记录。"
          )
          .font(.callout).foregroundStyle(Color.supportingText)
          Toggle("框选后松手即复制", isOn: $settings.quick)
        }.padding(.horizontal, 3)
      }
      HStack {
        Button("恢复默认", action: settings.restoreDefaults)
        Spacer()
        Button("完成", action: close).keyboardShortcut(.defaultAction).primaryAction()
      }
    }.padding(18).frame(width: 480)
  }
}

final class SettingsWindow: NSWindow {
  let settings: Preferences
  init(_ settings: Preferences) {
    self.settings = settings
    super.init(
      contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    title = "拾屏设置"
    let host = NSHostingController(
      rootView: SettingsView(settings: settings) { [weak self] in self?.close() })
    contentViewController = host
    setContentSize(host.view.fittingSize)
    center()
  }

  override func sendEvent(_ event: NSEvent) {
    if settings.recording != nil && event.type == .keyDown {
      if event.keyCode != kVK_Tab {
        if !event.isARepeat { settings.receive(event) }
        return
      }
      settings.recording = nil
    }
    super.sendEvent(event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if settings.recording != nil && event.type == .keyDown && event.keyCode != kVK_Tab {
      if !event.isARepeat { settings.receive(event) }
      return true
    }
    return handleEditingKey(event) || super.performKeyEquivalent(with: event)
  }

  override func close() {
    settings.recording = nil
    super.close()
  }

  override func resignKey() {
    settings.recording = nil
    super.resignKey()
  }

  override func cancelOperation(_ sender: Any?) { close() }
}

// 菜单栏应用没有常规的“编辑”菜单，由当前文本编辑器响应系统编辑键。
extension NSWindow {
  func handleEditingKey(_ event: NSEvent) -> Bool {
    guard let editor = firstResponder as? NSTextView else { return false }
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    if flags == [.shift, .command], event.charactersIgnoringModifiers?.lowercased() == "z" {
      editor.undoManager?.redo()
      return true
    }
    guard flags == .command else { return false }
    switch event.charactersIgnoringModifiers?.lowercased() {
    case "a": editor.selectAll(nil)
    case "c": editor.copy(nil)
    case "x": editor.cut(nil)
    case "v": editor.pasteAsPlainText(nil)
    case "z": editor.undoManager?.undo()
    default: return false
    }
    return true
  }
}
