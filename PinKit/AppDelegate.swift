import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private(set) var status: NSStatusItem!
  private let permissionItem = NSMenuItem(
    title: "", action: #selector(openScreenPrivacy), keyEquivalent: "")
  private let permissionHint = NSMenuItem(
    title: "", action: nil, keyEquivalent: "")
  private let permissionSeparator = NSMenuItem.separator()
  private var settings: Preferences!
  private let languageMenu = NSMenu()
  private let languageItem = NSMenuItem(title: "语言 / Language", action: nil, keyEquivalent: "")
  private let preferences = NSMenuItem(
    title: "", action: #selector(openSettings), keyEquivalent: ",")
  private let quit = NSMenuItem(
    title: "", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
  private var preferencesWindow: SettingsWindow?
  private var commands: [Command: NSMenuItem] = [:]
  private var tools: TextTools!
  private var toolPanel: TextToolPanel?
  private let resultItem = NSMenuItem(
    title: "", action: #selector(editResult), keyEquivalent: "")
  private var historyWindow: HistoryWindow?
  private var openingHistory: Task<Void, Never>?
  private var pins: PinBoard!
  private let resumeItem = NSMenuItem(
    title: "", action: #selector(resume), keyEquivalent: "")
  private let discardDraftItem = NSMenuItem(
    title: "", action: #selector(discardCaptureDraft), keyEquivalent: "")
  private let visibilityItem = NSMenuItem(
    title: "", action: #selector(toggleTools), keyEquivalent: "")
  private let lastAreaItem = NSMenuItem(title: "", action: #selector(repeatArea), keyEquivalent: "")
  private let pauseItem = NSMenuItem(
    title: "", action: #selector(toggleRecording), keyEquivalent: "")
  private let allPinsItem = NSMenuItem(title: "", action: #selector(togglePins), keyEquivalent: "")
  private let unlockItem = NSMenuItem(title: "", action: #selector(unlockPins), keyEquivalent: "")
  private(set) var session: CaptureController!

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard !ProcessInfo.processInfo.environment.keys.contains("XCTestConfigurationFilePath") else {
      return
    }
    LanguageSettings.shared.load(from: Preferences.appDefaults)
    configure(preferences: Preferences())
    if let message = settings.message {
      session.notice.show(message)
    } else if !Preferences.appDefaults.bool(forKey: "didShowShortcutHint") {
      let hints = [Command.history, .capture].compactMap { command in
        settings.shortcut.active(command).map { command.name + " " + $0.label }
      }
      if !hints.isEmpty { session.notice.show(hints.joined(separator: "   ·   ")) }
      Preferences.appDefaults.set(true, forKey: "didShowShortcutHint")
    }
  }

  func configure(preferences model: Preferences) {
    settings = model
    model.registerShortcuts()
    let menu = NSMenu()
    menu.delegate = self
    menu.autoenablesItems = false
    let history = model.history
    pins = PinBoard(clipboard: history.clipboard)
    session = CaptureController(settings: model, pins: pins)
    tools = TextTools(history.clipboard)
    session.onResult = { [weak self] text, allowed in
      self?.tools.receiveOCR(text, canRecord: allowed)
    }
    pins.onReview = { [weak self] in self?.session.recognizeImage($0, edit: true) }
    pins.onRecognize = { [weak self] clip in self?.session.recognizeImage(clip) }
    session.moreMenu = { [weak self] in self?.captureMenu() }
    session.editResult = { [weak self] in self?.editResult() }
    session.reviewResult = { [weak self] view in
      self?.showTool(json: false, canvas: view, fromPin: view == nil)
    }
    history.onFailure = { [weak self] in self?.session.notice.show($0) }
    history.onClear = { [weak self] in
      self?.historyWindow?.close()
      self?.session.discardDraft()
    }
    let center = NSWorkspace.shared.notificationCenter
    for event in [
      NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.screensDidSleepNotification,
    ] {
      center.addObserver(self, selector: #selector(discardCaptureDraft), name: event, object: nil)
    }
    pins.onReturn = { [weak self] in self?.session.resume() }
    permissionItem.target = self
    permissionHint.isEnabled = false
    for item in [permissionItem, permissionHint, permissionSeparator] {
      item.isHidden = true
      menu.addItem(item)
    }
    session.onPermissionNeeded = { [weak self] needed in
      self?.showPermissionHelp(needed)
    }
    for command in Command.allCases {
      if command == .ocr {
        resumeItem.target = self
        resumeItem.isHidden = true
        menu.addItem(resumeItem)
        discardDraftItem.target = self
        discardDraftItem.isHidden = true
        menu.addItem(discardDraftItem)
        visibilityItem.target = self
        visibilityItem.isHidden = true
        menu.addItem(visibilityItem)
        menu.addItem(.separator())
      }
      let item = menu.addItem(
        withTitle: command.name, action: #selector(runCommand(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = command
      commands[command] = item
      switch command {
      case .capture: menu.addItem(lastAreaItem)
      case .pin:
        menu.addItem(allPinsItem)
        menu.addItem(unlockItem)
      case .history: menu.addItem(pauseItem)
      default: break
      }
    }
    for item in [lastAreaItem, pauseItem, allPinsItem, unlockItem] { item.target = self }
    resultItem.target = self
    resultItem.isHidden = true
    menu.addItem(resultItem)
    menu.addItem(.separator())
    languageItem.submenu = languageMenu
    menu.addItem(languageItem)
    for choice in AppLanguage.allCases {
      let item = languageMenu.addItem(
        withTitle: choice.label, action: #selector(selectLanguage(_:)), keyEquivalent: "")
      item.representedObject = choice
      item.target = self
    }
    preferences.target = self
    menu.addItem(preferences)
    menu.addItem(quit)
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    status.button?.image = StatusIcon.make()
    status.menu = menu
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshLanguage), name: LanguageSettings.changed, object: nil)
    refreshLanguage()
    settings.shortcut.onPress = { [weak self] command in
      guard let self, settings.recording == nil else { return }
      run(command)
    }
  }

  @objc private func selectLanguage(_ sender: NSMenuItem) {
    guard let choice = sender.representedObject as? AppLanguage else { return }
    settings.selectLanguage(choice)
  }

  @objc private func refreshLanguage() {
    guard status?.menu != nil else { return }
    session.notice.dismiss()
    preferences.title = tr("设置…")
    quit.title = tr("退出拾屏")
    resumeItem.title = tr("继续编辑截图")
    discardDraftItem.title = tr("丢弃截图草稿")
    resultItem.title = tr("上次识字结果…")
    permissionItem.title = tr("打开录屏权限设置…")
    permissionHint.title = tr("允许录屏后，请退出并重新打开拾屏")
    status.button?.image?.accessibilityDescription = tr("拾屏")
    showPermissionHelp(!permissionItem.isHidden)
    for item in languageMenu.items {
      guard let choice = item.representedObject as? AppLanguage else { continue }
      item.title = choice.label
      item.state = choice == LanguageSettings.shared.selection ? .on : .off
    }
    updateMenuTitles()
  }

  private func showPermissionHelp(_ needed: Bool) {
    for item in [permissionItem, permissionHint, permissionSeparator] {
      item.isHidden = !needed
    }
    status.length = needed ? NSStatusItem.variableLength : NSStatusItem.squareLength
    status.button?.imagePosition = needed ? .imageLeading : .imageOnly
    status.button?.title = needed ? tr("录屏权限") : ""
    status.button?.toolTip = needed ? CaptureError.permission.localizedDescription : tr("拾屏")
  }

  @objc private func openScreenPrivacy() {
    if !PrivacyPane.screen.open() {
      session.notice.show(tr("请在系统设置的隐私与安全中打开「%@」。", PrivacyPane.screen.name))
    }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    for (item, symbol) in [
      (preferences, "gearshape"), (permissionItem, "lock.shield"), (languageItem, "globe"),
    ]
    where item.image == nil {
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    for (command, item) in commands where item.image == nil {
      item.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
    }
    updateMenuTitles()
  }

  private func updateMenuTitles() {
    lastAreaItem.title = tr("再次截取上次区域")
    lastAreaItem.isHidden = session.lastArea == nil || session.scrolling != nil
    allPinsItem.isHidden = pins.windows.isEmpty || session.scrolling != nil
    allPinsItem.title = pins.userHidden ? tr("显示全部贴图") : tr("隐藏全部贴图")
    unlockItem.isHidden =
      allPinsItem.isHidden || !pins.windows.contains(where: { $0.ignoresMouseEvents })
    unlockItem.title = tr("取消全部贴图穿透")
    pauseItem.isHidden = !settings.history.policy.enabled
    pauseItem.title = settings.history.policy.paused ? tr("恢复历史记录") : tr("暂停历史记录")
    visibilityItem.isHidden = session?.activeCanvas == nil
    resumeItem.isHidden =
      !session.canRestoreDraft && (visibilityItem.isHidden || pins.windows.isEmpty)
    discardDraftItem.isHidden = session.draft == nil
    visibilityItem.title = session?.activeCanvas?.hiddenTools == true ? tr("显示工具栏") : tr("隐藏工具栏")
    resultItem.isHidden = !tools.hasOCR && session.pendingResult == nil
    resultItem.title = session.pendingResult == nil ? tr("上次识字结果…") : tr("未复制的识字结果…")
    for (action, item) in commands {
      item.isEnabled = session.scrolling == nil
      let title =
        action == .ocr ? (session.activeCanvas == nil ? tr("框选识字") : tr("复制文字")) : action.name
      item.image?.accessibilityDescription = title
      item.title = title + (settings.shortcut.active(action).map { "    " + $0.label } ?? "")
    }
  }

  private func captureMenu() -> NSMenu {
    let menu = NSMenu()
    if let statusMenu = status.menu { menuNeedsUpdate(statusMenu) }
    let saveTitle =
      session.exportDirectory.map { tr("快速保存到 %@", $0.lastPathComponent) } ?? tr("快速保存…")
    menu.addItem(withTitle: saveTitle, action: #selector(quickSave), keyEquivalent: "").target =
      self
    if session.exportDirectory != nil {
      menu.addItem(
        withTitle: tr("更改快速保存文件夹…"), action: #selector(changeDirectory), keyEquivalent: ""
      ).target = self
    }
    menu.addItem(.separator())
    for command in [Command.history, .color, .json] {
      if let source = commands[command], let item = source.copy() as? NSMenuItem {
        menu.addItem(item)
      }
    }
    menu.addItem(.separator())
    for source in [visibilityItem, resumeItem, resultItem, preferences] where !source.isHidden {
      if let item = source.copy() as? NSMenuItem { menu.addItem(item) }
    }
    return menu
  }

  @objc private func discardCaptureDraft() { session?.discardDraft() }

  @objc private func resume() {
    if session.canRestoreDraft {
      prepareCommand(.capture)
      session.restoreDraft()
    } else {
      session.resume()
    }
  }
  @objc private func toggleTools() { session.toggleTools() }

  @objc private func quickSave() { session.activeCanvas?.output(.quickSave) }
  @objc private func changeDirectory() { session.chooseDirectory() }
  @objc private func togglePins() { pins.userHidden.toggle() }
  @objc private func unlockPins() { pins.unlockAll() }
  @objc private func toggleRecording() { settings.history.policy.paused.toggle() }
  @objc private func repeatArea() {
    prepareCommand(.capture)
    session.start(repeatArea: true)
  }

  func applicationDidChangeScreenParameters(_ notification: Notification) {
    session?.displaysChanged()
    pins?.reposition()
  }

  @objc private func openSettings() {
    cancelHistoryAction()
    session.cancelRecognition()
    dismissEditor()
    historyWindow?.close()
    if settings.history.restricted { settings.history.configureObservation() }
    if preferencesWindow == nil { preferencesWindow = SettingsWindow(settings) }
    NSApp.activate(ignoringOtherApps: true)
    preferencesWindow?.level = .pinKitDialog
    preferencesWindow?.makeKeyAndOrderFront(nil)
  }

  @objc private func runCommand(_ sender: NSMenuItem) {
    if let command = sender.representedObject as? Command { run(command) }
  }
  private func cancelHistoryAction() {
    openingHistory?.cancel()
    openingHistory = nil
    settings.history.smartPaste.invalidate()
  }

  private func showHistory() {
    let pending = openingHistory != nil
    cancelHistoryAction()
    if pending { return }
    if let historyWindow {
      historyWindow.close()
      return
    }
    let paste = settings.history.smartPaste
    guard paste.enabled, let app = paste.frontmost(),
      app.pid != ProcessInfo.processInfo.processIdentifier
    else {
      presentHistory()
      return
    }
    openingHistory = Task { [weak self] in
      var fallback: SmartPaste.CopyReason?
      let destination = await paste.prepare(for: app) { fallback = $0 }
      guard let self, !Task.isCancelled else { return }
      openingHistory = nil
      guard paste.frontmost() == app else { return }
      let reason: SmartPaste.CopyReason? =
        destination == nil ? paste.copyReason(for: app) ?? fallback ?? .unavailable : nil
      presentHistory(preserveFocus: true, destination: destination, reason: reason)
    }
  }

  private func presentHistory(
    preserveFocus: Bool = false, destination: SmartPaste.Destination? = nil,
    reason: SmartPaste.CopyReason? = nil
  ) {
    let window = HistoryWindow(history: settings.history, pins: pins, preserveFocus: preserveFocus)
    historyWindow = window
    window.model.destination = destination
    window.model.copyReason = reason
    let origin = ReturnFocus.source
    window.model.onEditImage = { [weak self] clip in self?.session.editImage(clip, returnTo: origin)
    }
    window.model.onTextCopied = { [weak self] text, allowed in
      guard let self else { return }
      session.receivedText(text, canRecord: allowed)
      session.notice.show(tr("文字已复制"), open: session.editResult)
    }
    window.model.onDelivered = { [weak self] in self?.finishAuxiliary(returnTo: origin) }
    window.model.imageText = { [weak self] clip in
      guard let self else { throw CancellationError() }
      return try await session.imageText(clip)
    }
    window.model.onReview = { [weak self, weak window] text, json, allowed in
      guard let self, let window, historyWindow === window else { return }
      cancelHistoryAction()
      window.model.destination = nil
      window.editingCopy = true
      window.orderOut(nil)
      let draft = TextTools(settings.history.clipboard)
      draft.editingJSON = json
      if json {
        draft.json = text
        if !allowed { draft.restrictRecording() }
      } else {
        draft.receiveOCR(text, canRecord: allowed)
      }
      presentEditor(draft, origin: .history) { [weak window, weak self] copied in
        guard let window else { return }
        window.editingCopy = false
        if copied {
          window.close()
          self?.finishAuxiliary(returnTo: origin)
        } else {
          window.makeKeyAndOrderFront(nil)
        }
      }
    }
    window.model.notify = { [weak self] in self?.session.notice.show($0) }
    window.model.openPrivacy = { [weak self] in
      self?.settings.historyVisible = true
      self?.openSettings()
    }
    window.onClose = { [weak self] in self?.historyWindow = nil }
    if !preserveFocus { NSApp.activate(ignoringOtherApps: true) }
    window.makeKeyAndOrderFront(nil)
  }

  @objc private func editResult() {
    session.takePendingResult()
    showTool(json: false, canvas: session.resultCanvas)
  }

  private func finishAuxiliary(returnTo origin: NSRunningApplication?) {
    if session.activeCanvas != nil {
      session.endTemporaryCapture()
    } else {
      ReturnFocus.restore(origin)
    }
  }

  private func showTool(json: Bool, canvas: CaptureView? = nil, fromPin: Bool = false) {
    let origin = ReturnFocus.source
    let parent = canvas ?? (fromPin ? nil : session.activeCanvas)
    cancelHistoryAction()
    session.cancelRecognition()
    historyWindow?.close()
    dismissEditor()
    tools.editingJSON = json
    tools.failure = nil
    let source: EditorOrigin =
      fromPin
      ? .pin : parent?.selectingText == true ? .regions : parent == nil ? .standalone : .selection
    presentEditor(tools, origin: source) { [weak self, weak parent] copied in
      if let parent {
        self?.session.returnFromText(parent, copied: copied)
      } else {
        ReturnFocus.restore(origin)
      }
    }
  }

  private func presentEditor(
    _ draft: TextTools, origin: EditorOrigin, completion: @escaping (Bool) -> Void
  ) {
    let panel = TextToolPanel(tools: draft, origin: origin)
    panel.onReturn = { [weak self] copied in
      self?.toolPanel = nil
      completion(copied)
    }
    toolPanel = panel
    NSApp.activate(ignoringOtherApps: true)
    panel.makeKeyAndOrderFront(nil)
  }

  private func dismissEditor() {
    toolPanel?.onReturn = nil
    toolPanel?.close()
    toolPanel = nil
    if let window = historyWindow, window.editingCopy { window.close() }
  }

  private func prepareCommand(_ command: Command) {
    session.cancelRecognition()
    session.notice.dismiss()
    dismissEditor()
    preferencesWindow?.close()
    if command != .history {
      cancelHistoryAction()
      historyWindow?.close()
    }
  }

  private func run(_ command: Command) {
    guard session.scrolling == nil, NSApp.modalWindow == nil else { return }
    prepareCommand(command)
    switch command {
    case .capture: session.start()
    case .scroll: session.start(.scroll)
    case .pin: session.pin()
    case .history: showHistory()
    case .json: showTool(json: true)
    case .ocr: session.start(.ocr)
    case .color: session.start(.color)
    }
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let history = settings?.history, history.hasPendingWrites || pins.saves.isSaving else {
      return .terminateNow
    }
    Task {
      guard await pins.saves.waitForSaves() else {
        sender.reply(toApplicationShouldTerminate: false)
        return
      }
      history.stopObserving()
      await history.flush()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  func applicationWillTerminate(_ notification: Notification) {
    NotificationCenter.default.removeObserver(self, name: LanguageSettings.changed, object: nil)
    openingHistory?.cancel()
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    session?.discardDraft()
    session?.finish()
    settings?.history.stop()
    settings?.shortcut.stop()
    if let status { NSStatusBar.system.removeStatusItem(status) }
  }
}
