import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@MainActor
final class Preferences: ObservableObject {
  static let appDefaults = UserDefaults(suiteName: "io.github.wanggang8.PinKit.preferences")!
  private let defaults: UserDefaults
  let shortcut = GlobalShortcut()
  let history: HistoryService
  #if DEBUG
    weak var shortcutHintView: NSView?
    let shortcutAnchors = NSMapTable<NSString, NSView>.strongToWeakObjects()
  #endif
  @Published private(set) var bindings: [Command: Shortcut] = [:]
  @Published var quick: Bool {
    didSet { defaults.set(quick, forKey: "quickCopy") }
  }
  @Published var historyVisible = false
  @Published var recording: Command? {
    didSet { if recording != oldValue { problems = [] } }
  }
  @Published private var problems: [() -> String] = []
  var message: String? { problems.isEmpty ? nil : problems.map { $0() }.joined(separator: "\n") }
  func selectLanguage(_ language: AppLanguage) {
    recording = nil
    LanguageSettings.shared.select(language, in: defaults)
  }

  init(
    defaults: UserDefaults = Preferences.appDefaults, clipboard: Clipboard = Clipboard(),
    store: HistoryStore? = nil
  ) {
    let url = URL.applicationSupportDirectory.appending(path: "PinKit/History/library.sqlite")
    let limits = HistoryPolicy.loadLimits(defaults)
    history = HistoryService(
      defaults: defaults, clipboard: clipboard,
      store: store
        ?? HistoryStore(url: url, maxCount: limits.count, maxBytes: limits.bytes, days: limits.days)
    )
    self.defaults = defaults
    quick = defaults.bool(forKey: "quickCopy")
    loadBindings()
  }

  var exportDirectory: URL? {
    get { defaults.url(forKey: "exportDirectory") }
    set { defaults.set(newValue, forKey: "exportDirectory") }
  }

  private func loadBindings() {
    for command in Command.allCases {
      do {
        if let data = defaults.data(forKey: command.preferenceKey) {
          bindings[command] = try JSONDecoder().decode(Shortcut.self, from: data)
        } else if !defaults.bool(forKey: command.preferenceKey + "Disabled") {
          bindings[command] = try command.defaultShortcut
        }
      } catch { problems.append { tr("%@快捷键未生效。%@", command.name, error.localizedDescription) } }
    }
  }

  func registerShortcuts() {
    // Existing custom shortcuts take precedence over newly introduced defaults.
    let custom = Set(Command.allCases.filter { defaults.data(forKey: $0.preferenceKey) != nil })
    let ordered =
      Command.allCases.filter { custom.contains($0) }
      + Command.allCases.filter { !custom.contains($0) }
    var conflicts: [() -> String] = []
    for command in ordered {
      guard let key = bindings[command] else { continue }
      do { try shortcut.set(key, for: command) } catch {
        conflicts.append { tr("%@快捷键未生效。%@", command.name, error.localizedDescription) }
      }
    }
    if !conflicts.isEmpty { problems = conflicts }
  }

  func update(_ value: Shortcut?, for command: Command) {
    do {
      if let value, value != bindings[command], value.isSystemShortcut {
        throw ShortcutError.systemShortcut
      }
      let data = try value.map { try JSONEncoder().encode($0) }
      try shortcut.set(value, for: command)
      defaults.set(data, forKey: command.preferenceKey)
      defaults.set(value == nil, forKey: command.preferenceKey + "Disabled")
      bindings[command] = value
      problems = []
      recording = nil
    } catch { problems = [{ tr("%@：%@", command.name, error.localizedDescription) }] }
  }

  func toggleRecording(_ command: Command) {
    recording = recording == command ? nil : command
  }

  func restoreShortcuts() {
    recording = nil
    problems = []
    for command in Command.allCases {
      do { try shortcut.set(nil, for: command) } catch {
        problems = [{ tr("%@：%@", command.name, error.localizedDescription) }]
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
      } catch { problems = [{ error.localizedDescription }] }
    }
  }
}

@MainActor
struct LoginItem {
  var read: () -> SMAppService.Status = { SMAppService.mainApp.status }
  var change: (Bool) throws -> Void = { enabled in
    if enabled {
      try SMAppService.mainApp.register()
    } else {
      try SMAppService.mainApp.unregister()
    }
  }
  private(set) var status: SMAppService.Status = .notRegistered
  private(set) var failure: String?

  mutating func refresh() {
    status = read()
    failure = nil
  }

  mutating func setEnabled(_ enabled: Bool) {
    refresh()
    guard status != .requiresApproval, enabled != (status == .enabled) else { return }
    do { try change(enabled) } catch { failure = error.localizedDescription }
    status = read()
  }
}

private struct StartupOptions: View {
  @ObservedObject private var language = LanguageSettings.shared
  @Binding var quick: Bool
  @State private var login = LoginItem()

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Toggle(
          tr("登录时自动启动拾屏"),
          isOn: Binding(
            get: { login.status == .enabled }, set: { login.setEnabled($0) })
        )
        .disabled(login.status == .requiresApproval)
        Spacer()
        Toggle(tr("框选后松手即复制"), isOn: $quick)
      }.frame(minHeight: 20)
      if login.status == .requiresApproval || login.failure != nil {
        HStack {
          Text(login.status == .requiresApproval ? tr("请在系统设置中允许登录时启动。") : login.failure ?? "")
            .font(.callout).foregroundStyle(Color.issueText).fixedSize(
              horizontal: false, vertical: true)
          Button(tr("打开系统设置")) { SMAppService.openSystemSettingsLoginItems() }
        }
      }
    }.padding(.horizontal, 12)
      .onAppear { login.refresh() }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
        event in
        if event.object is SettingsWindow { login.refresh() }
      }
  }
}

struct SettingsView: View {
  @ObservedObject private var language = LanguageSettings.shared
  @ObservedObject var settings: Preferences
  let close: () -> Void

  var body: some View {
    VStack(spacing: 8) {
      Picker(tr("设置分类"), selection: $settings.historyVisible) {
        Text(tr("通用与快捷键")).tag(false)
        Text(tr("历史与隐私")).tag(true)
      }.labelsHidden().pickerStyle(.segmented).controlSize(.large).frame(width: 306)
        .onChange(of: settings.historyVisible) { _, _ in settings.recording = nil }
      if settings.historyVisible {
        HistorySettings(history: settings.history, close: close)
      } else {
        general
      }
    }.padding(.top, 18).frame(
      width: 484, height: 542, alignment: .top
    )
    .background(Color(nsColor: .windowBackgroundColor))
  }
  private var general: some View {
    VStack(alignment: .leading, spacing: 14) {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          HStack {
            Label(tr("语言"), systemImage: "globe")
            Spacer()
            Picker(
              tr("语言"),
              selection: Binding(get: { language.selection }) { choice in
                // AppKit refreshes window titles when this picker changes. Finish the current SwiftUI update first.
                Task { @MainActor in settings.selectLanguage(choice) }
              }
            ) {
              Text(verbatim: AppLanguage.system.label).tag(AppLanguage.system)
              Text(verbatim: AppLanguage.chinese.label).tag(AppLanguage.chinese)
              Text(verbatim: AppLanguage.english.label).tag(AppLanguage.english)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
          }.padding(.horizontal, 12).frame(height: 32)
          StartupOptions(quick: $settings.quick)
          VStack(spacing: 3) {
            ForEach(Command.allCases, id: \.self) { command in
              HStack {
                Label(command.name, systemImage: command.symbol)
                Spacer()
                let value = settings.bindings[command]
                if value != nil && settings.shortcut.active(command) == nil {
                  Text(tr("未生效")).foregroundStyle(Color.issueText)
                }
                if value == nil, settings.recording == nil,
                  let suggested = try? command.defaultShortcut
                {
                  Button(tr("使用 %@", suggested.label)) { settings.update(suggested, for: command) }
                }
                let title = settings.recording == command ? tr("按下组合键") : value?.label ?? tr("未设置")
                Button {
                  settings.toggleRecording(command)
                } label: {
                  Text(title).lineLimit(1).frame(width: 94)
                }
                #if DEBUG
                  .background(ShortcutAnchor(settings: settings, command: command))
                #endif
                .focusable()
                .onKeyPress(.space, phases: .down) { _ in
                  Task { @MainActor in settings.toggleRecording(command) }
                  return .handled
                }
                .accessibilityLabel(tr("%@快捷键，%@", command.name, title))
                Button {
                  settings.update(nil, for: command)
                } label: {
                  Image(systemName: "xmark.circle").accessibilityLabel(tr("清除%@快捷键", command.name))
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
              ? tr("按新的组合键，Esc 取消，删除键清除。")
              : tr("点按键位可修改。打开历史不会自动开启记录。")
          )
          .font(.callout).foregroundStyle(Color.supportingText)
          #if DEBUG
            .background(ShortcutAnchor(settings: settings))
          #endif
        }.padding(.horizontal, 3)
      }
      HStack {
        Button(tr("还原快捷键"), action: settings.restoreShortcuts)
        Spacer()
        Button(tr("完成"), action: close).keyboardShortcut(.defaultAction).primaryAction()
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
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshLanguage), name: LanguageSettings.changed, object: nil)
    refreshLanguage()
    let host = NSHostingController(
      rootView: SettingsView(settings: settings) { [weak self] in self?.close() })
    contentViewController = host
    setContentSize(host.view.fittingSize)
    center()
  }

  @objc private func refreshLanguage() { title = tr("拾屏设置") }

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

#if DEBUG
  private struct ShortcutAnchor: NSViewRepresentable {
    let settings: Preferences
    var command: Command?
    func makeNSView(context: Context) -> NSView {
      let view = NSView()
      if let command {
        settings.shortcutAnchors.setObject(view, forKey: command.rawValue as NSString)
      } else {
        settings.shortcutHintView = view
      }
      return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
  }
#endif
