import Carbon.HIToolbox
import Combine
import SwiftUI
import UniformTypeIdentifiers

private struct PermissionSettings: View {
  @ObservedObject var paste: SmartPaste
  @ObservedObject private var language = LanguageSettings.shared
  @State private var trusted = false
  @State private var screen = false
  @State private var failed: PrivacyPane?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Toggle(tr("智能粘贴历史文字"), isOn: $paste.enabled)
        Spacer()
        if paste.enabled { link(.appControl) }
      }
      if paste.enabled && !trusted {
        Text(
          PrivacyPane.granular
            ? tr("当前仅复制。点「＋」选取拾屏，再按应用授权。无需允许控制整台 Mac。")
            : tr("需要辅助功能权限，当前仅复制。")
        )
        .foregroundStyle(Color.issueText)
      } else {
        Text(tr("仅粘贴到原输入框。无法确认时只复制，按住 ⌥ 可仅复制。"))
          .foregroundStyle(Color.supportingText)
      }
      Divider()
      HStack {
        Text(screen ? tr("截图权限已开启") : tr("当前拾屏未获得录屏权限"))
          .foregroundStyle(screen ? Color.primary : Color.issueText)
        Spacer()
        link(.screen)
      }
      if !screen {
        Text(tr("允许拾屏录屏后重新打开。若已开启仍无效，请核对授权的是「应用程序」里的当前版本。"))
          .foregroundStyle(Color.supportingText)
      }
      if let failed {
        Text(tr("请在系统设置的隐私与安全中打开「%@」。", failed.name))
          .foregroundStyle(Color.issueText)
      }
    }.font(.callout).fixedSize(horizontal: false, vertical: true)
      .onAppear { refresh() }
      .onChange(of: paste.enabled) { _, _ in refresh() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in refresh() }
  }

  private func link(_ pane: PrivacyPane) -> some View {
    Button(pane.name) { failed = pane.open() ? nil : pane }
  }

  private func refresh() {
    trusted = paste.enabled && paste.trusted()
    screen = CGPreflightScreenCaptureAccess()
  }
}

struct HistorySettings: View {
  @ObservedObject private var language = LanguageSettings.shared
  @ObservedObject var history: HistoryService
  let close: () -> Void
  @State private var confirming = false
  @State private var keepingStars = true
  @State private var selectionFailed = false

  private func chooseApplication() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.level = .pinKitDialog
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK else { return }
    guard let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty else {
      selectionFailed = true
      return
    }
    selectionFailed = false
    if !history.policy.exclusions.contains(id.lowercased()) {
      let existing = history.policy.excluded.trimmingCharacters(in: .whitespacesAndNewlines)
      history.policy.excluded = existing.isEmpty ? id : existing + ", " + id
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text(tr("仅存本机，最多 100 条或 200 MiB。关闭记录会保留已有内容。")).foregroundStyle(Color.supportingText)
            .fixedSize(horizontal: false, vertical: true)
          GroupBox {
            VStack(alignment: .leading, spacing: 10) {
              Toggle(tr("记录截图（复制、保存和贴出选区）"), isOn: $history.policy.captures)
              Toggle(tr("记录其他复制内容（文字、识字结果、普通图片）"), isOn: $history.policy.copies)
              Toggle(tr("包含其他应用的剪贴板内容"), isOn: $history.policy.external)
                .disabled(!history.policy.copies)
              if history.policy.external {
                Toggle(
                  tr("加快连续复制检测（耗电增加）"),
                  isOn: Binding(
                    get: { history.policy.rapid == true }, set: { history.policy.rapid = $0 }
                  )
                ).padding(.leading, 19)
              }
              if history.restricted {
                HStack {
                  Text(tr("外部记录已暂停，请在系统设置中允许粘贴。")).foregroundStyle(Color.issueText)
                  Button(tr("重新检查")) { history.configureObservation() }
                }
              }
              HStack {
                TextField(tr("排除应用的 Bundle ID，用逗号分隔"), text: $history.policy.excluded)
                  .accessibilityLabel(tr("排除应用"))
                Button(tr("选择应用…"), action: chooseApplication)
              }.disabled(!history.policy.external)
              if selectionFailed {
                Text(tr("未能读取应用标识符。")).foregroundStyle(Color.issueText)
              }
              Text(tr("设置排除后会跳过未知来源。未标记的密码等敏感内容可能被记录。"))
                .foregroundStyle(Color.supportingText).font(.callout)
            }.padding(6)
          }.fixedSize(horizontal: false, vertical: true)
          Toggle(tr("暂停全部记录"), isOn: $history.policy.paused)
          Divider()
          PermissionSettings(paste: history.smartPaste)
          if let issue = history.issue { Text(issue).foregroundStyle(Color.issueText) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
      }
      HStack {
        Button(tr("清除未收藏…")) {
          keepingStars = true
          confirming = true
        }
        Button(tr("清空全部历史…"), role: .destructive) {
          keepingStars = false
          confirming = true
        }
        Spacer()
        Button(tr("完成"), action: close).keyboardShortcut(.defaultAction).primaryAction()
      }
    }.padding(18)
      .alert(keepingStars ? tr("清除未收藏的历史？") : tr("清空全部历史和收藏？"), isPresented: $confirming) {
        Button(tr("取消"), role: .cancel) {}
        Button(keepingStars ? tr("清除") : tr("清空"), role: .destructive) {
          Task { await history.clear(keepingStars: keepingStars) }
        }
      } message: {
        Text(tr("此操作不能撤销。剪贴板、已保存文件和桌面贴图不受影响。"))
      }
  }
}

enum HistoryFilter: String, CaseIterable {
  case all = "全部"
  case captures = "截图"
  case images = "图片"
  case text = "文本"
  case stars = "收藏"
  func includes(_ row: HistoryRow) -> Bool {
    switch self {
    case .all: true
    case .captures: row.kind == .capture
    case .images: row.kind != .text
    case .text: row.kind == .text
    case .stars: row.star
    }
  }
}

@MainActor final class HistoryModel: ObservableObject {
  let history: HistoryService
  let pins: PinBoard
  var dismiss: () -> Void = {}
  var openPrivacy: () -> Void = {}
  var notify: (String) -> Void = { _ in }
  var onEditImage: (Clip) -> Void = { _ in }
  var onRecognize: (Clip, Int) -> Void = { _, _ in }
  @Published var destination: SmartPaste.Destination?
  @Published var optionHeld = false
  var copyReason: SmartPaste.CopyReason?
  var actionHint: String {
    if willPaste(current) {
      return optionHeld ? tr("仅复制") : tr("单击或回车粘贴   ·   ⌥ 仅复制   ·   ↑ ↓ 预览")
    }
    if current?.kind == .text, history.smartPaste.enabled, let copyReason { return copyReason.hint }
    return tr("单击或回车复制   ·   ↑ ↓ 预览   ·   ⌘1–9 快速复制")
  }
  func willPaste(_ row: HistoryRow?) -> Bool {
    row?.kind == .text && destination != nil && history.smartPaste.enabled
  }
  @Published private(set) var rows: [HistoryRow] = []
  @Published private(set) var matches: [String: HistoryMatch] = [:]
  @Published private(set) var results: [HistoryRow] = []
  @Published private(set) var searchTask: Task<Void, Never>?
  @Published var query = "" { didSet { if query != oldValue { refreshSearch() } } }
  @Published var filter: HistoryFilter = .all {
    didSet { if filter != oldValue { refreshSearch() } }
  }
  private var revision = 0
  private var removal: Task<HistoryStore.Entry, Error>?
  private var pointer: CGPoint?
  private var languageChange: AnyCancellable?

  var rowFrames: [String: CGRect] = [:]
  var listFrame: CGRect = .zero
  func hover(_ id: String, at point: CGPoint) {
    guard pointer != point, results.contains(where: { $0.id == id }) else { return }
    pointer = point
    selected = id
  }

  private func refreshSearch(preferred: String? = nil, fallbackIndex: Int = 0) {
    revision &+= 1
    removal?.cancel()
    searchTask?.cancel()
    searchTask = nil
    pointer = NSEvent.mouseLocation
    let candidates = rows.filter(filter.includes)
    func display(_ rows: [HistoryRow]) {
      results = rows
      if let preferred, rows.contains(where: { $0.id == preferred }) {
        selected = preferred
      } else {
        selected = rows.isEmpty ? nil : rows[min(fallbackIndex, rows.count - 1)].id
      }
    }
    matches = [:]
    guard active, !query.isEmpty else {
      display(candidates)
      return
    }
    func show(_ hits: [String: HistoryMatch]) {
      matches = hits
      display(
        HistoryMatch.Rank.allCases.flatMap { rank in
          candidates.filter { hits[$0.id]?.rank == rank }
        })
    }
    if !candidates.contains(where: \.truncated) {
      var hits: [String: HistoryMatch] = [:]
      for row in candidates { hits[row.id] = HistoryMatch.find(query, row: row) }
      show(hits)
      return
    }
    display([])
    searchTask = Task { [query] in
      do {
        let hits = try await history.store.search(query, in: candidates)
        try Task.checkCancellation()
        show(hits)
      } catch {
        if !Task.isCancelled { failure = error }
      }
      if !Task.isCancelled { searchTask = nil }
    }
  }

  @Published var selected: String?
  @Published private(set) var undoItem: (entry: HistoryStore.Entry, row: HistoryRow, index: Int)?
  @Published var failure: Error?
  var error: String? { failure?.localizedDescription }
  @Published private(set) var loading = true
  private var active = true
  private var working = false

  init(history: HistoryService, pins: PinBoard) {
    self.history = history
    self.pins = pins
    languageChange = NotificationCenter.default.publisher(for: LanguageSettings.changed)
      .sink { [weak self] _ in
        guard let self, active, !query.isEmpty else { return }
        refreshSearch(preferred: selected)
      }
  }
  var current: HistoryRow? { results.first { $0.id == selected } }

  func load() async {
    guard active, loading else { return }
    history.checkForChange()
    await history.flush()
    do {
      let values = try await history.store.list()
      guard active, loading else { return }
      rows = values
      refreshSearch()
    } catch {
      guard active, loading else { return }
      self.failure = error
    }
    loading = false
  }
  func close() {
    active = false
    destination = nil
    undoItem = nil
    rows = []
    if query.isEmpty { refreshSearch() } else { query = "" }
  }
  func step(_ delta: Int) {
    pointer = NSEvent.mouseLocation
    let list = results
    guard !list.isEmpty else { return }
    let i = list.firstIndex { $0.id == selected } ?? 0
    selected = list[min(list.count - 1, max(0, i + delta))].id
  }

  enum Action { case copy, pin, star, remove, edit, recognize, save }
  @discardableResult func submit(_ action: Action, on row: HistoryRow?, copyOnly: Bool = false)
    -> Task<Void, Never>
  {
    let count = action == .recognize ? history.clipboard.board.changeCount : nil
    return Task { [revision] in
      guard self.revision == revision else { return }
      await act(action, on: row, copyOnly: copyOnly, initialCount: count)
    }
  }
  func act(_ action: Action, on row: HistoryRow?, copyOnly: Bool = false, initialCount: Int? = nil)
    async
  {
    let visible = results
    guard active, !working, let id = row?.id, let index = visible.firstIndex(where: { $0.id == id })
    else {
      return
    }
    working = true
    failure = nil
    defer { working = false }
    let row = visible[index]
    let started = revision
    let change = action == .copy ? history.clipboard.board.changeCount : nil
    do {
      @MainActor func readClip() async throws -> Clip {
        let clip = try await history.store.clip(row.id)
        guard active, revision == started else { throw CancellationError() }
        return clip
      }
      switch action {
      case .edit, .recognize:
        let before = initialCount ?? history.clipboard.board.changeCount
        guard row.kind != .text else { return }
        let clip = try await readClip()
        dismiss()
        if action == .edit { onEditImage(clip) } else { onRecognize(clip, before) }
      case .save:
        guard row.kind != .text else { return }
        let clip = try await readClip()
        dismiss()
        NSApp.activate(ignoringOtherApps: true)
        do {
          _ = try await pins.saves.perform { try await ImageOutput.save(clip.data) }
        } catch { notify(error.localizedDescription) }
      case .pin:
        guard row.kind != .text else { return }
        let clip = try await readClip()
        try pins.pin(clip)
        dismiss()
      case .copy:
        let clip = try await readClip()
        guard change == history.clipboard.board.changeCount else { throw ClipboardError.changed }
        try history.clipboard.copy(clip)
        let target = copyOnly ? nil : destination
        let written = history.clipboard.ownChange
        dismiss()
        guard let target, let written, let text = clip.text else { return }
        let outcome = await history.smartPaste.deliver(
          text, to: target, clipboard: history.clipboard, change: written)
        switch outcome {
        case .inserted, .cancelled: break
        case .copied: notify(tr("已复制，未自动粘贴"))
        case .uncertain: notify(tr("已复制，请检查原输入框"))
        }
      case .star:
        try await history.store.star(row)
        if let i = rows.firstIndex(where: { $0.id == row.id }) { rows[i].star.toggle() }
        refreshSearch(preferred: selected, fallbackIndex: revision == started ? index : 0)
      case .remove:
        await history.flush()
        guard active, revision == started else { return }
        let operation = Task { try await history.store.remove(row) }
        removal = operation
        defer { removal = nil }
        let removed = try await operation.value
        guard active, let position = rows.firstIndex(where: { $0.id == row.id }) else { return }
        undoItem = (removed, rows[position], position)
        rows.remove(at: position)
        refreshSearch(preferred: selected, fallbackIndex: revision == started ? index : 0)
      }
    } catch is CancellationError {
      return
    } catch HistoryError.missing {
      if active, revision == started { discardStale(id) }
    } catch { self.failure = error }
  }
  func discardStale(_ id: String) {
    guard active, let position = rows.firstIndex(where: { $0.id == id }) else { return }
    if let index = undoItem?.index, position < index { undoItem?.index = index - 1 }
    rows.remove(at: position)
    matches[id] = nil
    results.removeAll { $0.id == id }
    if selected == id { selected = nil }
    failure = HistoryError.missing
  }
  func undo() async {
    guard active, !working, let entry = undoItem?.entry else { return }
    working = true
    defer { working = false }
    do {
      try await history.store.restore(entry)
      guard active, let undoItem else { return }
      self.undoItem = nil
      failure = nil
      // Keep the panel snapshot stable until the next open, including keyboard shortcuts.
      rows.insert(undoItem.row, at: undoItem.index)
      refreshSearch(preferred: undoItem.row.id)
    } catch { self.failure = error }
  }
}

private struct Thumbnail: View {
  let row: HistoryRow
  let store: HistoryStore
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
        let value = try await store.thumbnail(row.id, size: size)
        if !Task.isCancelled { image = value }
      } catch { failed = true }
    }
  }
}

private struct HistoryTextPreview: View {
  let row: HistoryRow
  let model: HistoryModel
  @State private var text: String?

  var body: some View {
    Group {
      if let text {
        MatchedHistoryText(text: text, ranges: model.matches[row.id]?.ranges ?? [])
      } else {
        Text(row.title).lineLimit(3)
      }
    }.task {
      do {
        let value = try await model.history.store.clip(row.id)
        if !Task.isCancelled { text = value.text }
      } catch HistoryError.missing {
        if !Task.isCancelled { model.discardStale(row.id) }
      } catch { if !Task.isCancelled { model.failure = error } }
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

private struct RowFrames: PreferenceKey {
  static let defaultValue: [String: CGRect] = [:]
  static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}

struct HistoryView: View {
  @ObservedObject private var language = LanguageSettings.shared
  @ObservedObject var model: HistoryModel
  @ObservedObject var history: HistoryService
  @FocusState private var search: Bool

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
      HistoryFilterPicker(filter: $model.filter).id(LanguageSettings.locale)
      Divider()
      if model.loading || model.searchTask != nil {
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
              }
            }.onChange(of: model.selected) { _, value in if let value { scroll.scrollTo(value) } }
          }.frame(width: 322)
            .onGeometryChange(for: CGRect.self) {
              $0.frame(in: .named("historyPanel"))
            } action: {
              model.listFrame = $0
            }
            .onPreferenceChange(RowFrames.self) { model.rowFrames = $0 }
          Divider()
          if let row = model.current {
            VStack(spacing: 8) {
              if row.kind == .text {
                HistoryTextPreview(row: row, model: model).id(model.query)
              } else {
                Thumbnail(row: row, store: history.store, size: 620)
                  .aspectRatio(CGSize(width: row.width, height: row.height), contentMode: .fit)
                Text(tr(row.kind == .capture ? "截图 · %@" : "图片 · %@", tr("%@ 像素", row.dimensions)))
                  .font(.caption).foregroundStyle(Color.supportingText).fixedSize(
                    horizontal: false, vertical: true)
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
          if let error = model.error ?? history.issue {
            Text(error).foregroundStyle(Color.issueText)
          } else if model.undoItem != nil {
            Text(tr("已从历史移除"))
            Button(tr("撤销")) { Task { await model.undo() } }
          } else if !results.isEmpty {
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
    HStack(spacing: 6) {
      Button {
        let copyOnly = (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(
          .option)
        model.submit(.copy, on: row, copyOnly: copyOnly)
      } label: {
        HStack {
          if row.kind == .text {
            Image(systemName: "text.alignleft").frame(width: 46).foregroundStyle(
              Color.supportingText)
          } else {
            Thumbnail(row: row, store: history.store, size: 100).frame(width: 46, height: 34)
              .clipShape(RoundedRectangle(cornerRadius: 4))
          }
          VStack(alignment: .leading, spacing: 3) {
            Group {
              if let hit = model.matches[row.id] {
                Text(hit.highlightedTitle())
              } else {
                Text(row.title)
              }
            }.lineLimit(1).fontWeight(.medium)
            HStack(spacing: 3) {
              Text(
                row.updated.formatted(
                  .relative(presentation: .named).locale(LanguageSettings.locale)))
              if row.kind != .text { Text("· " + row.dimensions) }
            }.font(.caption).foregroundStyle(Color.supportingText).lineLimit(1)
          }
          Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, minHeight: 51, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(.plain)
        .accessibilityAddTraits(model.selected == row.id ? .isSelected : [])
        .accessibilityHint(model.willPaste(row) ? tr("粘贴到原输入框，⌥ 仅复制") : tr("复制并关闭"))
        .help(model.willPaste(row) ? tr("粘贴到原输入框，⌥ 仅复制") : tr("复制并关闭"))
      if row.kind != .text { icon("pin", tr("直接贴图"), .pin, row) }
      icon(row.star ? "star.fill" : "star", row.star ? tr("取消收藏") : tr("添加收藏"), .star, row)
      icon("trash", tr("移除"), .remove, row)
    }.padding(.horizontal, 7)
      .background(
        model.selected == row.id ? Color.accentColor.opacity(0.18) : .clear,
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contextMenu {
        if row.kind != .text {
          Button(tr("重新标注")) { model.submit(.edit, on: row) }
          Button(tr("识别文字")) { model.submit(.recognize, on: row) }
          Button(tr("保存 PNG…")) { model.submit(.save, on: row) }
        } else {
          Button(tr("复制")) { model.submit(.copy, on: row, copyOnly: true) }
        }
      }
      .background {
        GeometryReader { proxy in
          Color.clear.preference(
            key: RowFrames.self, value: [row.id: proxy.frame(in: .named("historyPanel"))])
        }
      }
  }
  private func icon(
    _ name: String, _ help: String, _ action: HistoryModel.Action, _ row: HistoryRow
  ) -> some View {
    Button {
      model.submit(action, on: row)
      search = true
    } label: {
      Image(systemName: name).frame(width: 24, height: 30).contentShape(Rectangle())
    }.buttonStyle(.plain).help(help).accessibilityLabel(help)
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
    acceptsMouseMovedEvents = true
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

  func windowDidResignKey(_ notification: Notification) { if isVisible { close() } }
  func windowWillClose(_ notification: Notification) {
    delegate = nil
    model.close()
    contentViewController = nil
    onClose()
  }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .mouseMoved {
      let point = CGPoint(x: event.locationInWindow.x, y: frame.height - event.locationInWindow.y)
      if model.listFrame.contains(point),
        let row = model.rowFrames.first(where: { $0.value.contains(point) }),
        model.selected != row.key
      {
        model.hover(row.key, at: convertPoint(toScreen: event.locationInWindow))
      }
    }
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
      activate(model.current, copyOnly: event.modifierFlags.contains(.option))
      return
    }
    if event.type == .keyDown,
      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    {
      switch Int(event.keyCode) {
      case kVK_Escape:
        guard !event.isARepeat else { return }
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
  private func activate(_ row: HistoryRow?, copyOnly: Bool = false) {
    model.submit(.copy, on: row, copyOnly: copyOnly)
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
      let text = event.charactersIgnoringModifiers, let number = Int(text), (1...9).contains(number)
    {
      let rows = model.results
      if number <= rows.count && !event.isARepeat { activate(rows[number - 1]) }
      return true
    }
    return handleEditingKey(event) || super.performKeyEquivalent(with: event)
  }
}
