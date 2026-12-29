import Carbon.HIToolbox
import Combine
import SwiftUI

enum HistoryFilter: String, CaseIterable {
  case all = "全部"
  case captures = "截图"
  case images = "图片"
  case text = "文本"
  case files = "文件"
  case stars = "收藏"
  func includes(_ row: HistoryRow) -> Bool {
    switch self {
    case .all: true
    case .captures: row.kind == .capture
    case .images: row.kind.isImage
    case .files: row.kind == .files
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
  @Published var source: String? {
    didSet { if source != oldValue { refreshSearch() } }
  }
  @Published private(set) var pageSize = 100
  func extendPage() {
    if pageSize < results.count { pageSize += 100 }
  }
  @Published private(set) var sources: [String] = []
  private var revision = 0
  private var removal: Task<HistoryStore.Entry, Error>?
  private var pointer: CGPoint?
  private static let synchronousSearchBytes = 32 * 1024
  private var pendingStep = 0
  private var pendingCopy: (index: Int?, copyOnly: Bool, change: Int)?
  private let thumbnails = NSCache<NSString, CGImage>()
  private var languageChange: AnyCancellable?

  var rowFrames: [String: CGRect] = [:]
  var listFrame: CGRect = .zero
  func hover(_ id: String, at point: CGPoint) {
    guard pointer != point, results.contains(where: { $0.id == id }) else { return }
    pointer = point
    selected = id
  }

  private func refreshSearch(
    preferred: String? = nil, fallbackIndex: Int = 0, initialLoad: Bool = false
  ) {
    if !initialLoad {
      pendingStep = 0
      pendingCopy = nil
    }
    revision &+= 1
    removal?.cancel()
    searchTask?.cancel()
    searchTask = nil
    pointer = NSEvent.mouseLocation
    pageSize = 100
    let candidates = rows.filter { filter.includes($0) && (source == nil || $0.source == source) }
    func display(_ rows: [HistoryRow]) {
      let shown = selected
      results = rows
      if pendingStep != 0, !rows.isEmpty {
        selected = rows[min(pendingStep, rows.count - 1)].id
      } else if searchTask != nil, let shown, rows.contains(where: { $0.id == shown }) {
        selected = shown
      } else if let preferred, rows.contains(where: { $0.id == preferred }) {
        selected = preferred
      } else {
        selected = rows.isEmpty ? nil : rows[min(fallbackIndex, rows.count - 1)].id
      }
      if let index = rows.firstIndex(where: { $0.id == selected }) {
        pageSize = (index / 100 + 1) * 100
      }
      pendingStep = 0
      if let request = pendingCopy {
        pendingCopy = nil
        guard history.clipboard.board.changeCount == request.change else {
          failure = ClipboardError.changed
          return
        }
        copyResult(at: request.index, copyOnly: request.copyOnly)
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
    let bytes = candidates.reduce(0) { $0 + $1.preview.utf8.count }
    if candidates.count <= 100, bytes <= Self.synchronousSearchBytes,
      !candidates.contains(where: \.truncated)
    {
      var hits: [String: HistoryMatch] = [:]
      for row in candidates { hits[row.id] = HistoryMatch.find(query, row: row) }
      show(hits)
      return
    }
    results = []
    selected = nil
    searchTask = Task { [self, query] in
      do {
        let hits = try await history.store.search(query, in: candidates) { [weak self] hits in
          guard let self, !Task.isCancelled, active, pendingCopy == nil, pendingStep == 0 else {
            return
          }
          matches = hits
          results = candidates.filter { hits[$0.id] != nil }
          if !results.contains(where: { $0.id == selected }) { selected = results.first?.id }
        }
        try Task.checkCancellation()
        show(hits)
      } catch {
        if !Task.isCancelled {
          pendingStep = 0
          pendingCopy = nil
          failure = error
        }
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
    thumbnails.totalCostLimit = 4 * 1024 * 1024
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
      sources = Set(values.compactMap(\.source)).sorted()
      refreshSearch(initialLoad: true)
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
    thumbnails.removeAllObjects()
    rows = []
    if query.isEmpty { refreshSearch() } else { query = "" }
  }

  func thumbnail(_ id: String, size: Int) async throws -> CGImage {
    try Task.checkCancellation()
    guard active else { throw CancellationError() }
    let key = "\(id)-\(size)" as NSString
    if let image = thumbnails.object(forKey: key) { return image }
    let image = try await history.store.thumbnail(id, size: size)
    try Task.checkCancellation()
    guard active, rows.contains(where: { $0.id == id }) else { throw CancellationError() }
    thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
    return image
  }

  func confirm(index: Int? = nil, copyOnly: Bool = false) {
    guard active else { return }
    if loading || (searchTask != nil && !results.indices.contains(index ?? 0)) || pendingStep != 0 {
      pendingCopy = (index, copyOnly, history.clipboard.board.changeCount)
    } else {
      copyResult(at: index, copyOnly: copyOnly)
    }
  }

  private func copyResult(at index: Int?, copyOnly: Bool) {
    if let index {
      guard results.indices.contains(index) else { return }
      submit(.copy, on: results[index], copyOnly: copyOnly)
    } else if let current {
      submit(.copy, on: current, copyOnly: copyOnly)
    }
  }

  func step(_ delta: Int) {
    if loading
      || (searchTask != nil
        && (results.isEmpty || pendingStep != 0 || (delta > 0 && selected == results.last?.id)))
    {
      pendingCopy = nil
      let currentIndex = results.firstIndex(where: { $0.id == selected }) ?? 0
      pendingStep = max(0, (pendingStep == 0 ? currentIndex : pendingStep) + delta)
      return
    }
    pointer = NSEvent.mouseLocation
    let list = results
    guard !list.isEmpty else { return }
    let i = list.firstIndex { $0.id == selected } ?? 0
    let target = min(list.count - 1, max(0, i + delta))
    if target >= pageSize { extendPage() }
    selected = list[target].id
  }

  enum Action { case copy, pin, star, remove, edit, recognize, save }
  @discardableResult func submit(_ action: Action, on row: HistoryRow?, copyOnly: Bool = false)
    -> Task<Void, Never>
  {
    let count = action == .recognize || action == .copy ? history.clipboard.board.changeCount : nil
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
    let change = action == .copy ? initialCount ?? history.clipboard.board.changeCount : nil
    do {
      @MainActor func readClip() async throws -> Clip {
        let clip = try await history.store.clip(row.id)
        guard active, revision == started else { throw CancellationError() }
        return clip
      }
      switch action {
      case .edit, .recognize:
        let before = initialCount ?? history.clipboard.board.changeCount
        guard row.kind.isImage else { return }
        let clip = try await readClip()
        dismiss()
        if action == .edit { onEditImage(clip) } else { onRecognize(clip, before) }
      case .save:
        guard row.kind.isImage else { return }
        let clip = try await readClip()
        dismiss()
        NSApp.activate(ignoringOtherApps: true)
        do {
          _ = try await pins.saves.perform { try await ImageOutput.save(clip.data) }
        } catch { notify(error.localizedDescription) }
      case .pin:
        guard row.kind.isImage else { return }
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
        case .inserted, .requested, .cancelled: break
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
        thumbnails.removeAllObjects()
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
    thumbnails.removeAllObjects()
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
  @State private var offset: Int?

  var body: some View {
    VStack {
      if let page {
        MatchedHistoryText(text: page.text, ranges: page.ranges).id(page.bounds.location)
        if page.total > HistoryPage.length {
          HStack {
            Button(tr("上一段")) { offset = max(0, page.bounds.location - HistoryPage.length) }
              .disabled(page.bounds.location == 0)
            Spacer()
            Text(tr("复制保留全文")).foregroundStyle(Color.supportingText)
            Spacer()
            Button(tr("下一段")) { offset = NSMaxRange(page.bounds) }
              .disabled(NSMaxRange(page.bounds) >= page.total)
          }.font(.callout).controlSize(.small)
        }
      } else {
        Text(row.title).lineLimit(3)
      }
    }.task(id: offset) {
      do {
        let value = try await model.history.store.preview(
          row, offset: offset, matches: model.matches[row.id]?.ranges ?? [])
        if !Task.isCancelled { page = value }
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
                ForEach(results.prefix(model.pageSize)) { row in entry(row).id(row.id) }
                if results.count > model.pageSize {
                  ProgressView().controlSize(.small).id(model.pageSize).onAppear {
                    model.extendPage()
                  }
                }
              }
            }.onChange(of: model.selected, initial: true) { _, value in
              if let value { scroll.scrollTo(value) }
            }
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
              if !row.kind.isImage {
                HistoryTextPreview(row: row, model: model).id(model.query)
              } else {
                Thumbnail(row: row, model: model, size: 620)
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
    HStack(spacing: 6) {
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
      }.buttonStyle(.plain)
        .accessibilityAddTraits(model.selected == row.id ? .isSelected : [])
        .accessibilityHint(model.willPaste(row) ? tr("粘贴到原输入框，⌥ 仅复制") : tr("复制并关闭"))
        .help(model.willPaste(row) ? tr("粘贴到原输入框，⌥ 仅复制") : tr("复制并关闭"))
      if row.kind.isImage { icon("pin", tr("直接贴图"), .pin, row) }
      icon(row.star ? "star.fill" : "star", row.star ? tr("取消收藏") : tr("添加收藏"), .star, row)
      icon("trash", tr("移除"), .remove, row)
    }.padding(.horizontal, 7)
      .background(
        model.selected == row.id ? Color.accentColor.opacity(0.18) : .clear,
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contextMenu {
        if row.kind.isImage {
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
      model.confirm(copyOnly: event.modifierFlags.contains(.option))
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
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
      let text = event.charactersIgnoringModifiers, let number = Int(text), (1...9).contains(number)
    {
      if !event.isARepeat { model.confirm(index: number - 1) }
      return true
    }
    return handleEditingKey(event) || super.performKeyEquivalent(with: event)
  }
}
