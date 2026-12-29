import AppKit
import ScreenCaptureKit

final class CapturePanel: NSPanel {
  override var canBecomeKey: Bool { true }

  override func resignKey() {
    canvas.endPan()
    super.resignKey()
  }

  let canvas: CaptureView

  init(frame: FrozenDisplay) {
    canvas = CaptureView(frame: frame)
    super.init(
      contentRect: frame.display.bounds, styleMask: .borderless,
      backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    hasShadow = false
    hidesOnDeactivate = false
    level = .pinKitCapture
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    isExcludedFromWindowsMenu = true
    contentView = canvas
  }
}

@MainActor
final class CaptureController {
  let pins: PinBoard
  let notice = Notice()
  var freeze: () async throws -> [FrozenDisplay] = ScreenCapture().freeze
  var onPermissionNeeded: (Bool) -> Void = { _ in }
  var savePNG: (Data) async throws -> Bool = ImageOutput.save
  var presentAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
  var recognizeText: @MainActor (CGImage, CGRect) async throws -> String = {
    [recognizer = TextRecognizer()] in try await recognizer.recognize($0, rect: $1)
  }
  var recognizeClip: @MainActor (Clip) async throws -> String = {
    try await TextRecognizer().recognize($0)
  }
  var onResult: (String, Bool) -> Void = { _, _ in }
  var editResult: () -> Void = {}
  var moreMenu: () -> NSMenu? = { nil }
  private(set) var recognition: Task<Void, Never>?
  private let settings: Preferences
  private var panels: [CapturePanel] = []
  private(set) var task: Task<Void, Never>?
  private var previousApplication: NSRunningApplication?

  init(settings: Preferences, pins: PinBoard) {
    self.settings = settings
    self.pins = pins
  }
  func resume() {
    guard let panel = panels.first else { return }
    NSApp.activate(ignoringOtherApps: true)
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(panel.canvas)
  }
  func toggleTools() {
    guard let view = activeCanvas else { return }
    view.toggleTools()
    pins.hidden = view.picking || view.hiddenTools
  }
  func pin() {
    if let view = activeCanvas {
      view.output(.pin)
      return
    }
    Task {
      do { try await pins.paste() } catch { showError(error, title: tr("无法贴图")) }
    }
  }
  enum Destination { case save, quickSave, copy, pin }
  private(set) var lastArea: LastArea?
  var exportDirectory: URL? { settings.exportDirectory }
  func chooseDirectory() {
    if let url = ImageOutput.chooseDirectory(current: exportDirectory) {
      settings.exportDirectory = url
    }
  }

  var activeCanvas: CaptureView? {
    panels.first { $0.canvas.editor.selection != nil }?.canvas
  }

  enum Purpose { case capture, color, ocr, scroll }
  private(set) var scrolling: ScrollCapture?
  var scrollSource: ScrollCapture.Source?

  private func beginScroll(_ view: CaptureView) {
    guard scrolling == nil, task == nil, !view.busy, !view.longImage,
      let selection = view.editor.selection, let area = view.selectionInScreen,
      let panel = view.window, let screen = panel.screen
    else { return }
    guard !view.hasEdits else {
      notice.show(tr("请在标注前开始滚动截图"), near: view)
      return
    }
    let display = view.frameImage.display
    let rect = selection.rect
    guard display.bounds == panel.frame else {
      notice.show(CaptureError.displayChanged.localizedDescription, near: view)
      return
    }
    let pinsWereHidden = pins.hidden
    pins.hidden = true
    notice.dismiss()
    // WindowServer can keep a closing capture panel hit-testable during its animation.
    let target: ScrollTarget?
    do {
      target = scrollSource == nil ? try ScrollTarget.below(panel, area: area) : nil
      guard target?.application != .current else { throw ScrollTargetError.missing }
    } catch {
      pins.hidden = pinsWereHidden
      notice.show(error.localizedDescription, near: view)
      return
    }
    let selectionWindow = panel.windowNumber
    let session = ScrollCapture(area: area, screen: screen.visibleFrame, target: target)
    scrolling = session
    for panel in panels {
      panel.animationBehavior = .none
      panel.ignoresMouseEvents = true
      panel.close()
    }
    panels.removeAll()
    session.onFinish = { [weak self, weak session] result in
      guard let self, let session, self.scrolling === session else { return }
      session.close()
      self.scrolling = nil
      switch result {
      case .success(let image):
        self.present([FrozenDisplay(display: display, image: image)], purpose: .capture)
        self.panels.first?.canvas.selectLongImage()
      case .failure(let error):
        self.finish()
        if error is ScrollTargetError {
          self.notice.show(error.localizedDescription)
        } else {
          self.report(error)
        }
      case nil:
        self.finish()
      }
    }
    session.start(display: display, rect: rect, dismissing: selectionWindow, source: scrollSource)
  }

  func cancelRecognition() {
    guard recognition != nil else { return }
    recognition?.cancel()
    endRecognition()
  }

  private func endRecognition() {
    recognition = nil
    activeCanvas?.operation = nil
  }

  func start(_ purpose: Purpose = .capture, repeatArea: Bool = false) {
    guard scrolling == nil, task == nil, NSApp.modalWindow == nil else { return }
    cancelRecognition()
    if let canvas = activeCanvas {
      if canvas.picking && purpose != .color { completeColor(nil) }
      if purpose == .scroll && !canvas.longImage {
        beginScroll(canvas)
        return
      }
      if purpose == .ocr {
        canvas.recognizeSelection()
        return
      }
      if purpose == .color {
        pins.hidden = true
        canvas.purpose = .color
        return
      }
    }
    guard mayReplaceCanvas() else { return }
    if panels.isEmpty {
      previousApplication = NSWorkspace.shared.frontmostApplication
    }
    for panel in panels { panel.canvas.operation = .refreshing }
    task = Task {
      defer {
        for panel in panels where panel.canvas.operation == .refreshing {
          panel.canvas.operation = nil
        }
        task = nil
      }
      do {
        let frames = try await freeze()
        try Task.checkCancellation()
        onPermissionNeeded(false)
        if repeatArea, let lastArea,
          let screen = frames.first(where: { $0.display == lastArea.display }),
          let selection = lastArea.selection(in: screen)
        {
          present([screen], purpose: .capture)
          panels.first?.canvas.restoreRegion(selection)
        } else {
          if repeatArea { lastArea = nil }
          present(frames, purpose: purpose)
        }
      } catch {
        guard !Task.isCancelled else { return }
        if panels.isEmpty { previousApplication = nil }
        if error as? CaptureError == .permission || (error as? SCStreamError)?.code == .userDeclined
        {
          onPermissionNeeded(true)
        } else {
          report(error)
        }
      }
    }
  }

  private func mayReplaceCanvas() -> Bool {
    if let canvas = activeCanvas, canvas.hasEdits {
      let alert = NSAlert()
      alert.window.level = .pinKitDialog
      alert.messageText = tr("要开始新的截图吗？")
      alert.informativeText = tr("新截图会丢弃当前标注和撤销记录。")
      alert.addButton(withTitle: tr("继续编辑")).keyEquivalent = "\r"
      alert.addButton(withTitle: tr("放弃并新截")).hasDestructiveAction = true
      guard presentAlert(alert) == .alertSecondButtonReturn else { return false }
    }
    return true
  }

  func editImage(_ clip: Clip) {
    guard task == nil, scrolling == nil, mayReplaceCanvas(),
      let screen = pins.targetScreen(),
      let display = Display.connected.first(where: { $0.bounds == screen.frame })
    else { return }
    cancelRecognition()
    task = Task {
      defer { task = nil }
      do {
        let image = try await Task.detached(priority: .userInitiated) { try clip.image() }.value
        try Task.checkCancellation()
        guard Selection(CGRect(x: 0, y: 0, width: image.width, height: image.height)) != nil else {
          notice.show(tr("图片过小，无法标注。"))
          return
        }
        let frame = FrozenDisplay(display: display, image: image, canRecord: clip.canRecord)
        present([frame], purpose: .capture)
        panels.first?.canvas.selectLongImage()
      } catch { if !Task.isCancelled { report(error) } }
    }
  }

  func present(_ frames: [FrozenDisplay], purpose: Purpose) {
    for panel in panels { panel.close() }
    pins.capturing = true
    pins.hidden = purpose == .color
    panels = frames.map { CapturePanel(frame: $0) }
    NSApp.activate(ignoringOtherApps: true)
    for panel in panels {
      panel.canvas.moreMenu = moreMenu
      panel.canvas.quickCopy = settings.quick
      panel.canvas.purpose = purpose
      panel.canvas.onCancel = { [weak self] in
        guard let self else { return }
        if recognition != nil { cancelRecognition() } else { finish() }
      }
      panel.canvas.onColor = { [weak self] in self?.completeColor($0) }
      panel.canvas.onOCR = { [weak self, weak panel] selection in
        guard let panel else { return }
        self?.recognize(panel.canvas, selection: selection, closeOnSuccess: false)
      }
      panel.canvas.onScroll = { [weak self, weak panel] in
        if let panel { self?.beginScroll(panel.canvas) }
      }
      panel.canvas.onSelection = { [weak self, weak panel] in
        guard let self, let panel else { return }
        for other in panels where other !== panel { other.close() }
        panels = [panel]
        if panel.canvas.purpose != .scroll { pins.hidden = false }
        if panel.canvas.purpose == .scroll {
          panel.canvas.purpose = .capture
          beginScroll(panel.canvas)
        } else if panel.canvas.purpose == .ocr, let selection = panel.canvas.editor.selection {
          panel.canvas.purpose = .capture
          recognize(panel.canvas, selection: selection, closeOnSuccess: true)
        } else if settings.quick && !panel.canvas.longImage && !panel.canvas.keepEditing {
          panel.canvas.output(.copy)
        }
      }
      panel.canvas.onVisibility = { [weak self] in self?.toggleTools() }
      panel.canvas.onOutput = { [weak self, weak panel] selection, destination in
        guard let panel else { return }
        self?.deliver(panel.canvas, selection: selection, to: destination)
      }
      panel.orderFront(nil)
      panel.makeFirstResponder(panel.canvas)
    }
    let current = panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first
    current?.makeKeyAndOrderFront(nil)
  }

  private func completeColor(_ value: String?) {
    if let value {
      do {
        try pins.clipboard.copy(.text(value))
        notice.show(tr("%@ 已复制", value))
      } catch { showError(error, title: tr("未能复制色值")) }
    }
    if let canvas = activeCanvas {
      canvas.purpose = .capture
      pins.hidden = canvas.hiddenTools
    } else {
      finish()
    }
  }

  private func recognize(_ view: CaptureView, selection: Selection, closeOnSuccess: Bool) {
    recognize(near: view, canRecord: view.frameImage.canRecord, closeOnSuccess: closeOnSuccess) {
      let input = try await Renderer.recognitionInput(view.frameImage.image, selection: selection)
      try Task.checkCancellation()
      return try await self.recognizeText(input.0, input.1)
    }
  }

  func recognizeImage(_ clip: Clip, initialCount: Int? = nil) {
    guard scrolling == nil, task == nil else { return }
    cancelRecognition()
    recognize(
      near: nil, canRecord: clip.canRecord, closeOnSuccess: false, initialCount: initialCount
    ) {
      try await self.recognizeClip(clip)
    }
  }

  private func recognize(
    near view: CaptureView?, canRecord: Bool, closeOnSuccess: Bool,
    initialCount: Int? = nil, readText: @escaping @MainActor () async throws -> String
  ) {
    guard recognition == nil else { return }
    view?.operation = .recognizing
    if view == nil { notice.show(tr("正在识字…")) }
    let change = initialCount ?? pins.clipboard.board.changeCount
    let revision = settings.history.revision
    recognition = Task {
      do {
        let text = try await readText()
        try Task.checkCancellation()
        endRecognition()
        guard pins.clipboard.board.changeCount == change else {
          notice.show(tr("剪贴板已更新，未复制识字结果。"), near: view) { [onResult, editResult] in
            onResult(text, canRecord)
            editResult()
          }
          return
        }
        onResult(text, canRecord)
        do {
          var result = Clip.text(text)
          result.canRecord = canRecord
          try pins.clipboard.copy(
            result, record: canRecord && revision == settings.history.revision)
        } catch {
          notice.show(error.localizedDescription, near: view, open: editResult)
          return
        }
        if closeOnSuccess { finish() }
        notice.show(tr("文字已复制"), near: view, open: editResult)
      } catch {
        guard recognition != nil && !Task.isCancelled else { return }
        endRecognition()
        notice.show(error.localizedDescription, near: view)
      }
    }
  }

  private func deliver(_ view: CaptureView, selection: Selection, to destination: Destination) {
    guard task == nil else { return }
    view.operation = .exporting
    let image = view.frameImage.image
    let history = settings.history
    let revision = history.revision
    let change = destination == .copy ? pins.clipboard.board.changeCount : nil
    task = Task {
      defer {
        task = nil
        view.operation = nil
      }
      do {
        let data = try await Task.detached(priority: .userInitiated) {
          try Renderer.png(image, selection: selection)
        }.value
        try Task.checkCancellation()
        var clip = Clip(kind: .capture, data: data, canRecord: view.frameImage.canRecord)
        clip.indexableCapture = !selection.marks.contains {
          $0.tool == .mosaic || $0.tool == .solid
        }
        let area =
          view.longImage
          ? nil
          : LastArea(
            display: view.frameImage.display,
            size: view.frameImage.pixelSize, rect: selection.rect)
        switch destination {
        case .save, .quickSave:
          let saved = try await pins.saves.perform {
            if destination == .save { return try await self.savePNG(data) }
            if self.exportDirectory == nil { self.chooseDirectory() }
            guard let directory = self.exportDirectory else { return false }
            let file = try await ImageOutput.quickSave(data, to: directory)
            self.notice.show(tr("已保存到 %@", file.lastPathComponent), near: view)
            return true
          }
          guard saved, !Task.isCancelled else { return }
          if revision == history.revision { history.record(clip) }
        case .copy:
          guard change == pins.clipboard.board.changeCount else {
            notice.show(tr("剪贴板已更新，保留选区供再次复制。"), near: view)
            return
          }
          try pins.clipboard.copy(clip, record: revision == history.revision)
          finish()
        case .pin:
          try pins.pin(clip)
          if revision == history.revision { history.record(clip) }
          finish()
        }
        if let area { lastArea = area }
      } catch {
        if !Task.isCancelled || destination == .save || destination == .quickSave { report(error) }
      }
    }
  }

  func displaysChanged() {
    lastArea = nil
    if let scrolling {
      scrolling.interrupt(CaptureError.displayChanged)
      return
    }
    guard !panels.isEmpty || task != nil else { return }
    guard let view = activeCanvas, let window = view.window else {
      finish()
      report(CaptureError.displayChanged)
      return
    }
    let screen =
      Display.connected.first { $0.id == view.frameImage.display.id } ?? Display.connected.first
    guard let screen else {
      finish()
      return
    }
    window.setFrame(screen.bounds, display: true)
    view.needsLayout = true
    view.needsDisplay = true
  }

  func finish() {
    scrolling?.close()
    scrolling = nil
    cancelRecognition()
    pins.capturing = false
    pins.hidden = false
    task?.cancel()
    for panel in panels { panel.close() }
    panels.removeAll()
    if NSApp.isActive, let previousApplication, previousApplication != .current {
      previousApplication.activate()
    }
    previousApplication = nil
  }

  private func report(_ error: Error) {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.window.level = .pinKitDialog
    alert.messageText = tr("未能完成截图")
    alert.informativeText = error.localizedDescription
    _ = presentAlert(alert)
  }
}
