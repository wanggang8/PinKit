import Carbon.HIToolbox
import Combine
import SwiftUI

private struct Thumbnail: View {
  let row: HistoryRow
  let model: HistoryModel
  let size: Int
  @State private var image: CGImage?
  @State private var failed = false
  var body: some View {
    Group {
      if let image {
        Image(decorative: image, scale: 2).resizable().scaledToFit()
      } else {
        Image(systemName: failed ? "exclamationmark.triangle" : "photo").foregroundStyle(
          Color.supportingText)
      }
    }.onDisappear { image = nil }.task(id: row.id) {
      image = nil
      failed = false
      do {
        let value = try await model.thumbnail(row.id, size: size)
        if !Task.isCancelled { image = value }
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

private struct HistoryTextPreview: View {
  let row: HistoryRow
  let model: HistoryModel
  @State private var page: HistoryPage?
  @State private var pageIndex = 0
  @State private var displayedIndex = 0

  var body: some View {
    VStack {
      if let page {
        MatchedHistoryText(text: page.text, ranges: page.ranges).id(page.bounds.location)
        if page.total > HistoryPage.length {
          HStack {
            Button(tr("上一段")) { pageIndex = displayedIndex - 1 }
              .disabled(page.bounds.location == 0)
            Spacer()
            Text(tr("复制保留全文")).foregroundStyle(Color.supportingText)
            Spacer()
            Button(tr("下一段")) { pageIndex = displayedIndex + 1 }
              .disabled(NSMaxRange(page.bounds) >= page.total)
          }.font(.callout).controlSize(.small)
        }
      } else {
        Text(row.title).lineLimit(3)
      }
    }.task(id: pageIndex) {
      do {
        let value = try await model.history.store.preview(
          row, offset: nil, matches: model.matches[row.id]?.ranges ?? [], pageIndex: pageIndex)
        if !Task.isCancelled {
          page = value
          displayedIndex = pageIndex
        }
      } catch HistoryError.missing {
        if !Task.isCancelled { model.discardStale(row.id) }
      } catch { if !Task.isCancelled { model.failure = error } }
    }
  }
}

private actor SourceIconCache {
  static let shared = SourceIconCache()
  private let cache = NSCache<NSURL, CGImage>()

  init() { cache.countLimit = 64 }

  func icon(for url: URL) -> CGImage? {
    if let cached = cache.object(forKey: url as NSURL) { return cached }
    guard !Task.isCancelled else { return nil }
    // Icon Services may defer rendering until the first draw. Finish that work off the main actor.
    let image = NSWorkspace.shared.icon(forFile: url.path)
    var rect = CGRect(x: 0, y: 0, width: 40, height: 40)
    guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
      let context = Renderer.bitmap(width: 40, height: 40)
    else { return nil }
    context.interpolationQuality = .high
    context.draw(cg, in: CGRect(x: 0, y: 0, width: 40, height: 40))
    guard let result = context.makeImage() else { return nil }
    cache.setObject(result, forKey: url as NSURL)
    return result
  }
}

struct HistorySourceLabel: View {
  let id: String
  var size: CGFloat = 14
  @State private var icon: CGImage?
  @State private var app: URL?

  var body: some View {
    HStack(spacing: 4) {
      if let icon {
        Image(decorative: icon, scale: 2).resizable().frame(width: size, height: size)
      }
      Text(verbatim: app?.deletingPathExtension().lastPathComponent ?? id)
        .lineLimit(1).truncationMode(.middle)
    }.help(id).task(id: id, priority: .utility) {
      icon = nil
      app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
      if let app {
        let value = await SourceIconCache.shared.icon(for: app)
        if !Task.isCancelled { icon = value }
      }
    }
  }
}

private struct HistoryFilterPicker: View {
  @Binding var filter: HistoryFilter

  var body: some View {
    Picker(tr("筛选"), selection: $filter) {
      ForEach(HistoryFilter.allCases, id: \.self) { option in
        Text(tr(option.rawValue)).tag(option)
      }
    }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
  }
}

struct HistoryRowControl: Hashable {
  let id: String
  let action: HistoryModel.Action?
}

#if DEBUG
  private struct RowFrames: PreferenceKey {
    static let defaultValue: [HistoryRowControl: CGRect] = [:]
    static func reduce(
      value: inout [HistoryRowControl: CGRect], nextValue: () -> [HistoryRowControl: CGRect]
    ) {
      value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
  }
#endif

extension View {
  fileprivate func historyControl(
    _ focus: FocusState<HistoryRowControl?>.Binding, _ control: HistoryRowControl
  ) -> some View {
    let button = focused(focus, equals: control)
    #if DEBUG
      return button.background {
        GeometryReader { proxy in
          Color.clear.preference(
            key: RowFrames.self, value: [control: proxy.frame(in: .named("historyPanel"))])
        }
      }
    #else
      return button
    #endif
  }
}

struct HistoryView: View {
  @ObservedObject private var language = LanguageSettings.shared
  @ObservedObject var model: HistoryModel
  @ObservedObject var history: HistoryService
  @FocusState private var search: Bool
  @FocusState private var focusedRow: HistoryRowControl?
  @State private var hoveredID: String?

  var body: some View {
    let results = model.results
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass").foregroundStyle(Color.supportingText)
        TextField(tr("搜索截图和剪贴板"), text: $model.query).autocorrectionDisabled().textFieldStyle(
          .plain
        ).font(.title3).focused(
          $search
        ).frame(minHeight: 24)
        if !model.query.isEmpty {
          Button {
            model.query = ""
            search = true
          } label: {
            Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(
              Color.supportingText
            )
            .frame(width: 24, height: 24).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityLabel(tr("清空搜索")).help(tr("清空搜索"))
        }
      }
      .padding(.horizontal, 14).padding(.vertical, 7)
      .floatingControls(radius: 20)
      HStack {
        HistoryFilterPicker(filter: $model.filter).id(LanguageSettings.locale)
        if !model.sources.isEmpty {
          Menu {
            Picker(tr("来源应用"), selection: $model.source) {
              Text(tr("所有应用")).tag(String?.none)
              ForEach(model.sources, id: \.self) { source in
                Text(
                  NSWorkspace.shared.urlForApplication(withBundleIdentifier: source)?
                    .deletingPathExtension().lastPathComponent ?? source
                ).tag(Optional(source))
              }
            }
          } label: {
            Label(
              tr("来源应用"),
              systemImage: model.source == nil
                ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
            )
            .labelStyle(.iconOnly)
          }.fixedSize().help(model.source ?? tr("来源应用"))
        }
      }
      Divider()
      if model.loading || (model.searchTask != nil && results.isEmpty) {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if results.isEmpty {
        ContentUnavailableView {
          Label(emptyTitle, systemImage: model.query.isEmpty ? "clock" : "magnifyingglass")
            .foregroundStyle(Color.supportingText)
        } description: {
          Text(emptyHelp).foregroundStyle(Color.supportingText)
        } actions: {
          if !history.policy.enabled || history.policy.paused {
            Button(tr("打开历史与隐私设置")) { model.openPrivacy() }
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HStack(spacing: 12) {
          ScrollViewReader { scroll in
            ScrollView {
              LazyVStack(spacing: 2) {
                ForEach(results) { row in entry(row).id(row.id) }
                if model.hasMore {
                  ProgressView().controlSize(.small).id(model.pageSize).onAppear {
                    model.extendPage()
                  }
                }
              }
            }.onChange(of: model.selected, initial: true) { _, value in
              if let value { scroll.scrollTo(value) }
            }
          }.frame(width: 322)
            #if DEBUG
              .onPreferenceChange(RowFrames.self) { model.rowFrames = $0 }
            #endif
          Divider()
          if let row = model.current {
            VStack(spacing: 8) {
              if row.unavailable {
                Label(tr("原始内容不可用"), systemImage: "exclamationmark.triangle")
                  .foregroundStyle(Color.issueText)
              }
              if !row.kind.isImage && !row.unavailable {
                HistoryTextPreview(row: row, model: model).id(model.query)
              } else if row.kind.isImage {
                Thumbnail(row: row, model: model, size: 620)
                  .aspectRatio(CGSize(width: row.width, height: row.height), contentMode: .fit)
                Text(tr(row.kind == .capture ? "截图 · %@" : "图片 · %@", tr("%@ 像素", row.dimensions)))
                  .font(.caption).foregroundStyle(Color.supportingText).fixedSize(
                    horizontal: false, vertical: true)
              }
              if !row.unavailable && row.kind != .files {
                HStack {
                  if model.reviewing {
                    ProgressView().controlSize(.small)
                    Text(row.kind.isImage ? tr("正在识字…") : tr("正在读取…")).font(.callout)
                    Button(tr("取消")) { model.cancelReview() }
                  } else {
                    Button(row.kind.isImage ? tr("编辑文字") : tr("编辑副本")) {
                      model.submit(.review, on: row)
                    }.help(row.kind.isImage ? tr("编辑文字 ⌘E") : tr("编辑副本 ⌘E"))
                    if row.kind.isImage {
                      Button(tr("复制文字")) { model.submit(.recognize, on: row) }.primaryAction()
                    }
                  }
                }.controlSize(.small)
              }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).id(row.id)
          }
        }
      }
      if !results.isEmpty || model.undoItem != nil || model.error != nil
        || history.issue != nil || history.restricted
      {
        Divider()
        HStack {
          if let row = model.discardRequest {
            Text(tr("永久移除失效记录和剩余预览？")).foregroundStyle(Color.issueText)
            Button(tr("取消")) { model.discardRequest = nil }
            Button(tr("永久移除"), role: .destructive) { model.submit(.discard, on: row) }
          } else if let error = model.error ?? history.issue {
            Text(error).foregroundStyle(Color.issueText)
          } else if model.undoItem != nil {
            Text(tr("已从历史移除"))
            Button(tr("撤销")) { model.submitUndo() }
          } else if !results.isEmpty {
            if model.searchTask != nil {
              ProgressView().controlSize(.small).accessibilityLabel(tr("正在搜索全文"))
            }
            Text(model.actionHint).foregroundStyle(Color.supportingText)
              .fixedSize(horizontal: false, vertical: true)
          }
          Spacer()
          if !history.policy.enabled {
            Text(tr("记录已关闭"))
          } else if history.policy.paused {
            Text(tr("已暂停"))
          } else if history.restricted {
            Text(tr("外部记录已暂停"))
          }
        }.font(.callout).frame(minHeight: 16)
      }
    }.padding(18).frame(width: 650, height: 460).coordinateSpace(name: "historyPanel")
      .background(Color(nsColor: .windowBackgroundColor))
      .onAppear { search = true }
      .onChange(of: model.filter) { search = true }
      .task { await model.load() }
  }

  private var emptyTitle: String {
    if !model.query.isEmpty { return tr("没有匹配项") }
    if !history.policy.enabled { return tr("历史记录未开启") }
    if history.policy.paused { return tr("已暂停记录") }
    if model.filter == .captures && !history.policy.captures { return tr("截图记录未开启") }
    if model.filter == .text && !history.policy.copies { return tr("其他复制记录未开启") }
    return model.filter == .stars ? tr("还没有收藏") : tr("暂无记录")
  }
  private var emptyHelp: String {
    if !model.query.isEmpty { return tr("试试其他关键词或分类。") }
    if !history.policy.enabled { return tr("在「设置 → 历史与隐私」中选择要记录的内容。") }
    return tr("检查「历史与隐私」里的记录范围。")
  }

  private func entry(_ row: HistoryRow) -> some View {
    let hint =
      row.unavailable
      ? HistoryError.unavailable.localizedDescription
      : (model.willPaste(row) ? tr("粘贴到原输入框，⌥ 仅复制") : tr("复制并关闭"))
    return HStack(spacing: 6) {
      Button {
        let copyOnly = (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(
          .option)
        model.submit(.copy, on: row, copyOnly: copyOnly)
      } label: {
        HStack {
          if !row.kind.isImage {
            Image(systemName: row.kind == .files ? "doc.on.doc" : row.format.icon).frame(width: 46)
              .foregroundStyle(
                Color.supportingText)
          } else {
            Thumbnail(row: row, model: model, size: 100).frame(width: 46, height: 34)
              .clipShape(RoundedRectangle(cornerRadius: 4))
          }
          VStack(alignment: .leading, spacing: 3) {
            Group {
              if row.unavailable {
                Text(tr("原始内容不可用")).foregroundStyle(Color.issueText)
              } else if let hit = model.matches[row.id] {
                Text(hit.highlightedTitle())
              } else {
                Text(row.title)
              }
            }.lineLimit(1).fontWeight(.medium)
            HStack(spacing: 3) {
              Text(
                row.updated.formatted(
                  .relative(presentation: .named).locale(LanguageSettings.locale)))
              if let source = row.source {
                HistorySourceLabel(id: source)
              } else if row.kind.isImage {
                Text("· " + row.dimensions)
              } else if row.format != .plain {
                Text("· " + row.format.name)
              }
            }.font(.caption).foregroundStyle(Color.supportingText).lineLimit(1)
          }
          Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, minHeight: 51, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(.plain).disabled(row.unavailable)
        .historyControl($focusedRow, .init(id: row.id, action: .copy))
        .accessibilityAddTraits(model.selected == row.id ? .isSelected : [])
        .accessibilityHint(hint)
        .help(hint)
      if row.kind.isImage && !row.unavailable { icon("pin", tr("直接贴图"), .pin, row) }
      icon("trash", tr("移除"), .remove, row)
      icon(row.star ? "star.fill" : "star", row.star ? tr("取消收藏") : tr("添加收藏"), .star, row)
      Button {
        model.preview(row.id)
        search = true
      } label: {
        Image(systemName: model.selected == row.id ? "eye.fill" : "eye")
          .foregroundStyle(model.selected == row.id ? Color.accentColor : Color.primary)
          .frame(width: 24, height: 30).contentShape(Rectangle())
      }.buttonStyle(.plain).help(tr("仅预览，不复制")).accessibilityLabel(tr("预览 %@", row.title))
        .historyControl($focusedRow, .init(id: row.id, action: nil))
    }.padding(.horizontal, 7)
      .contentShape(Rectangle())
      .onHover { inside in
        if inside { hoveredID = row.id } else if hoveredID == row.id { hoveredID = nil }
      }
      .background(
        model.selected == row.id
          ? Color.accentColor.opacity(0.14)
          : hoveredID == row.id ? Color.primary.opacity(0.06) : .clear,
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contextMenu {
        if !row.unavailable && row.kind.isImage {
          Button(tr("直接贴图")) { model.submit(.pin, on: row) }
          Button(tr("重新标注")) { model.submit(.edit, on: row) }
          Button(tr("复制文字")) { model.submit(.recognize, on: row) }
          Button(tr("编辑文字…")) { model.submit(.review, on: row) }
          Button(tr("保存 PNG…")) { model.submit(.save, on: row) }
        } else if !row.unavailable {
          Button(tr("复制")) { model.submit(.copy, on: row, copyOnly: true) }
          if row.kind == .text {
            Button(tr("编辑副本")) { model.submit(.review, on: row) }
          }
        }
        if !row.unavailable { Divider() }
        Button(row.star ? tr("取消收藏") : tr("添加收藏")) { model.submit(.star, on: row) }
        Button(tr("移除")) { model.submit(.remove, on: row) }
      }
  }
  private func icon(
    _ name: String, _ help: String, _ action: HistoryModel.Action, _ row: HistoryRow
  ) -> some View {
    let visible =
      model.selected == row.id || hoveredID == row.id || focusedRow?.id == row.id
      || (action == .star && row.star)
    return Button {
      model.submit(action, on: row)
      search = true
    } label: {
      Image(systemName: name).opacity(visible ? 1 : 0)
        .frame(width: 24, height: 30).contentShape(Rectangle())
    }.buttonStyle(.plain).help(help).accessibilityLabel(help)
      .historyControl($focusedRow, .init(id: row.id, action: action))
      .allowsHitTesting(visible)
  }
}

final class HistoryWindow: NSPanel, NSWindowDelegate {
  let model: HistoryModel
  var onClose: () -> Void = {}
  init(history: HistoryService, pins: PinBoard, preserveFocus: Bool = false) {
    let model = HistoryModel(history: history, pins: pins)
    self.model = model
    var style: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
    if preserveFocus { style.insert(.nonactivatingPanel) }
    super.init(
      contentRect: .zero, styleMask: style, backing: .buffered,
      defer: false)
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshLanguage), name: LanguageSettings.changed, object: nil)
    refreshLanguage()
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      standardWindowButton(button)?.isHidden = true
    }
    isReleasedWhenClosed = false
    level = .pinKitDialog
    delegate = self
    model.dismiss = { [weak self] in self?.close() }
    let host = NSHostingController(rootView: HistoryView(model: model, history: history))
    host.safeAreaRegions = []
    contentViewController = host
    setFrame(NSRect(origin: .zero, size: host.view.fittingSize), display: false)
    center()
  }
  @objc private func refreshLanguage() { title = tr("截图与剪贴板历史") }
  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    let accepted = super.makeFirstResponder(responder)
    if accepted, let editor = firstResponder as? NSTextView, editor.isFieldEditor {
      editor.enabledTextCheckingTypes = 0
    }
    return accepted
  }

  var editingCopy = false
  func windowDidResignKey(_ notification: Notification) { if isVisible && !editingCopy { close() } }
  func windowWillClose(_ notification: Notification) {
    delegate = nil
    model.close()
    contentViewController = nil
    onClose()
  }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .flagsChanged { model.optionHeld = event.modifierFlags.contains(.option) }
    if let editor = firstResponder as? NSTextView, editor.hasMarkedText() {
      if event.type == .keyDown && event.keyCode == kVK_Escape {
        let marked = editor.markedRange()
        editor.insertText("", replacementRange: marked)
        editor.inputContext?.discardMarkedText()
        return
      }
      super.sendEvent(event)
      return
    }
    let listFocus =
      firstResponder == nil || firstResponder === self
      || (firstResponder as? NSTextView)?.isFieldEditor == true
    if event.type == .keyDown && listFocus && !event.isARepeat
      && (event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter)
      && event.modifierFlags.intersection([.command, .control, .shift]).isEmpty
    {
      model.confirm(copyOnly: event.modifierFlags.contains(.option))
      return
    }
    if event.type == .keyDown,
      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    {
      switch Int(event.keyCode) {
      case kVK_Escape:
        guard !event.isARepeat else { return }
        if model.reviewing {
          model.cancelReview()
          return
        }
        if model.discardRequest != nil {
          model.discardRequest = nil
          return
        }
        if model.query.isEmpty { close() } else { model.query = "" }
        return
      case kVK_UpArrow where listFocus:
        model.step(-1)
        return
      case kVK_DownArrow where listFocus:
        model.step(1)
        return
      default: break
      }
    }
    super.sendEvent(event)
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if (firstResponder as? NSTextView)?.hasMarkedText() == true {
      return super.performKeyEquivalent(with: event)
    }
    if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
      let text = event.charactersIgnoringModifiers, let number = Int(text), (1...9).contains(number)
    {
      if !event.isARepeat { model.confirm(index: number - 1) }
      return true
    }
    if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
      event.keyCode == kVK_ANSI_E,
      let row = model.current, row.kind != .files, !row.unavailable
    {
      if !event.isARepeat { model.submit(.review, on: row) }
      return true
    }
    return handleEditingKey(event) || super.performKeyEquivalent(with: event)
  }
}
