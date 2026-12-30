import AppKit
import Combine

enum HistoryFilter: String, CaseIterable {
  case all = "全部"
  case captures = "截图"
  case images = "图片"
  case text = "文本"
  case files = "文件"
  case stars = "收藏"
  func includes(_ row: HistoryRow) -> Bool { includes(HistoryKey(row)) }
  func includes(_ row: HistoryKey) -> Bool {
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
  var onTextCopied: (String, Bool) -> Void = { _, _ in }
  var onDelivered: () -> Void = {}
  var onReview: (String, Bool, Bool) -> Void = { _, _, _ in }
  var imageText: (Clip) async throws -> String = { _ in throw UtilityError.recognitionFailed }
  @Published private var command: (id: UUID, action: Action, task: Task<Void, Never>)?
  var reviewing: Bool { command?.action == .review || command?.action == .recognize }
  @Published var destination: SmartPaste.Destination?
  @Published var optionHeld = false
  var copyReason: SmartPaste.CopyReason?
  var actionHint: String {
    if current?.unavailable == true { return HistoryError.unavailable.localizedDescription }
    if willPaste(current) {
      return optionHeld ? tr("仅复制") : tr("单击或回车粘贴   ·   ⌥ 仅复制   ·   ↑ ↓ 预览")
    }
    if current?.kind == .text, history.smartPaste.enabled, let copyReason { return copyReason.hint }
    return tr("单击或回车复制   ·   ↑ ↓ 预览   ·   ⌘1–9 快速复制")
  }
  func willPaste(_ row: HistoryRow?) -> Bool {
    row?.unavailable == false && row?.kind == .text && destination != nil
      && history.smartPaste.enabled
  }
  @Published private(set) var rows: [HistoryRow] = []
  @Published private(set) var matches: [String: HistoryMatch] = [:]
  @Published private(set) var results: [HistoryRow] = []
  @Published private(set) var searchTask: Task<Void, Never>?
  @Published var query = "" { didSet { if query != oldValue { refreshSearch(refine: true) } } }
  @Published var filter: HistoryFilter = .all {
    didSet { if filter != oldValue { refreshSearch() } }
  }
  @Published var source: String? {
    didSet { if source != oldValue { refreshSearch() } }
  }
  var pageSize: Int { max(HistoryStore.pageCount, results.count) }
  private var directory: [HistoryKey]?
  private var orderedIDs = [String]()
  private var fetchedCount = 0
  private var refinement: HistoryRefinement?
  var hasMore: Bool { directory != nil && fetchedCount < orderedIDs.count }
  func extendPage() {
    guard active, hasMore, searchTask == nil else { return }
    let before = rows.count
    searchTask = Task {
      do {
        repeat {
          try Task.checkCancellation()
          let n = min(orderedIDs.count, fetchedCount + HistoryStore.pageCount)
          let part = try await history.store.page(Array(orderedIDs[fetchedCount..<n]))
          try Task.checkCancellation()
          fetchedCount = n
          rows.append(contentsOf: part)
          results = rows
        } while hasMore && (pendingStep >= rows.count || rows.count == before)
        if pendingStep != 0 || pendingCopy != nil {
          finishSelection(preferred: selected, fallback: 0)
        }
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
  @Published private(set) var sources: [String] = []
  private var revision = 0
  private var removal: Task<HistoryStore.Entry, Error>?
  private static let synchronousSearchBytes = 32 * 1024
  private var pendingStep = 0
  // A provisional first hit must not replace an explicit choice or an undo target.
  private var chosenDuringSearch: String?
  private var pendingCopy: (index: Int?, copyOnly: Bool, change: Int)?
  private let thumbnails = NSCache<NSString, CGImage>()
  private var languageChange: AnyCancellable?

  #if DEBUG
    var rowFrames: [HistoryRowControl: CGRect] = [:]
  #endif
  private func select(_ id: String) {
    if searchTask != nil { chosenDuringSearch = id }
    selected = id
  }

  func preview(_ id: String) {
    guard active, discardRequest == nil, results.contains(where: { $0.id == id }) else {
      return
    }
    cancelRead()
    pendingStep = 0
    select(id)
    failure = nil
  }

  private func refreshSearch(
    preferred: String? = nil, fallbackIndex: Int = 0, initialLoad: Bool = false,
    refine: Bool = false
  ) {
    if !initialLoad {
      cancelRead()
      pendingStep = 0
    }
    discardRequest = nil
    chosenDuringSearch = nil
    revision &+= 1
    removal?.cancel()
    searchTask?.cancel()
    searchTask = nil
    let previous = refine ? refinement : nil
    refinement = nil
    matches = [:]
    if let directory, active {
      refreshPages(
        directory: directory, previous: previous, preferred: preferred, fallback: fallbackIndex,
        initial: initialLoad)
      return
    }
    var candidates = rows.filter { filter.includes($0) && (source == nil || $0.source == source) }
    if let previous {
      let eligible = Set(
        previous.candidates(for: query, in: candidates.map(HistoryKey.init)).map(\.id))
      candidates.removeAll { !eligible.contains($0.id) }
    }
    func display(_ rows: [HistoryRow]) {
      results = rows
      finishSelection(preferred: preferred, fallback: fallbackIndex)
    }
    guard active, !query.isEmpty else {
      display(candidates)
      return
    }
    func show(_ hits: [String: HistoryMatch]) {
      refinement = HistoryRefinement(query: query, hits: Set(hits.keys))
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
        let hits = try await history.store.search(query, in: candidates) {
          [weak self, candidates] hits in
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

  private func finishSelection(preferred: String?, fallback: Int) {
    if pendingStep != 0, !results.isEmpty {
      selected = results[min(pendingStep, results.count - 1)].id
    } else {
      let shown = searchTask == nil ? nil : selected
      let retained = [chosenDuringSearch, preferred, shown].compactMap { $0 }.first { id in
        results.contains { $0.id == id }
      }
      selected = retained ?? (results.isEmpty ? nil : results[min(fallback, results.count - 1)].id)
    }
    chosenDuringSearch = nil
    if let request = discardRequest, current?.id != request.id || current?.unavailable != true {
      discardRequest = nil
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

  private func refreshPages(
    directory: [HistoryKey], previous: HistoryRefinement?, preferred: String?, fallback: Int,
    initial: Bool
  ) {
    let filtered = directory.filter {
      filter.includes($0) && (source == nil || $0.source == source)
    }
    let keys = previous?.candidates(for: query, in: filtered) ?? filtered
    orderedIDs = []
    fetchedCount = 0
    if initial && query.isEmpty && filter == .all && source == nil && pendingStep < rows.count {
      orderedIDs = keys.map(\.id)
      fetchedCount = rows.count
      results = rows
      finishSelection(preferred: nil, fallback: 0)
      return
    }
    results = []
    selected = nil
    searchTask = Task { [self, query] in
      do {
        var ids: [String]
        if query.isEmpty {
          ids = keys.map(\.id)
        } else {
          let hits = try await history.store.pagedSearch(query, in: keys) {
            [weak self] hits, first in
            guard let self, active, !Task.isCancelled, pendingStep == 0, pendingCopy == nil else {
              return
            }
            matches = hits
            rows = first
            results = first
            if !first.contains(where: { $0.id == selected }) {
              selected = first.first(where: { $0.id == preferred })?.id ?? first.first?.id
            }
          }
          try Task.checkCancellation()
          matches = hits
          refinement = HistoryRefinement(query: query, hits: Set(hits.keys))
          ids = HistoryMatch.Rank.allCases.flatMap { rank in
            keys.compactMap { hits[$0.id]?.rank == rank ? $0.id : nil }
          }
        }
        var loaded = [HistoryRow]()
        var cursor = 0
        var anchor: String?
        var goal = fallback
        while cursor < ids.count {
          // The user can choose a different partial result while a page is being read.
          let requested = chosenDuringSearch ?? preferred ?? selected
          if requested != anchor {
            anchor = requested
            goal = requested.flatMap { ids.firstIndex(of: $0) } ?? fallback
          }
          guard loaded.count <= max(goal, pendingStep, HistoryStore.pageCount - 1) else { break }
          let end = min(ids.count, cursor + HistoryStore.pageCount)
          loaded += try await history.store.page(Array(ids[cursor..<end]))
          try Task.checkCancellation()
          cursor = end
        }
        try Task.checkCancellation()
        orderedIDs = ids
        fetchedCount = cursor
        rows = loaded
        results = loaded
        finishSelection(preferred: preferred, fallback: fallback)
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
  private var undoing = false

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
      let snapshot = try await history.store.snapshot()
      guard active, loading else { return }
      rows = snapshot.rows
      directory = snapshot.keys.count > HistoryStore.pageCount ? snapshot.keys : nil
      sources = Set(snapshot.keys.compactMap(\.source)).sorted()
      refreshSearch(initialLoad: true)
    } catch {
      guard active, loading else { return }
      self.failure = error
    }
    loading = false
  }
  func close() {
    active = false
    cancelRead()
    destination = nil
    undoItem = nil
    thumbnails.removeAllObjects()
    rows = []
    directory = nil
    orderedIDs = []
    fetchedCount = 0
    sources = []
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
    guard active, discardRequest == nil else { return }
    if loading || (searchTask != nil && !results.indices.contains(index ?? 0)) || pendingStep != 0 {
      cancelRead()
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
    cancelRead()
    discardRequest = nil
    if loading
      || (searchTask != nil
        && (results.isEmpty || pendingStep != 0 || (delta > 0 && selected == results.last?.id)))
    {
      let currentIndex = results.firstIndex(where: { $0.id == selected }) ?? 0
      pendingStep = max(0, (pendingStep == 0 ? currentIndex : pendingStep) + delta)
      return
    }
    let list = results
    guard !list.isEmpty else { return }
    let i = list.firstIndex { $0.id == selected } ?? 0
    if i + delta >= list.count && hasMore {
      pendingStep = i + delta
      extendPage()
      return
    }
    let target = min(list.count - 1, max(0, i + delta))
    select(list[target].id)
  }

  func cancelReview() {
    if reviewing { cancelRead() }
  }

  private func cancelRead() {
    pendingCopy = nil
    guard let command, command.action.isRead else { return }
    self.command = nil
    command.task.cancel()
  }

  @Published var discardRequest: HistoryRow?
  enum Action: Hashable {
    case copy, pin, star, remove, discard, edit, recognize, review, save

    var isRead: Bool {
      switch self {
      case .copy, .review, .recognize, .edit, .save, .pin: true
      case .star, .remove, .discard: false
      }
    }
  }

  // Take ownership before yielding. The old reader may ignore cancellation until after our write.
  private func beginCommand() -> Bool {
    guard active, !undoing, command == nil || command?.action.isRead == true else { return false }
    cancelRead()
    pendingStep = 0
    return true
  }

  private func canDiscard(_ row: HistoryRow) -> Bool {
    discardRequest?.id == row.id && selected == row.id && row.unavailable
  }

  @discardableResult func submit(
    _ action: Action, on row: HistoryRow?, copyOnly: Bool = false, initialCount: Int? = nil
  ) -> Task<Void, Never> {
    guard let row, let index = results.firstIndex(where: { $0.id == row.id }) else {
      return Task {}
    }
    // A stale confirmation must not cancel a newer command.
    let target = results[index]
    guard action != .discard || canDiscard(target), beginCommand() else { return Task {} }
    if action == .remove && target.unavailable {
      // Present the confirmation at input time, before pagination can replace this row.
      failure = nil
      select(target.id)
      discardRequest = target
      return Task {}
    }
    if action != .discard { discardRequest = nil }
    if action == .review || action == .recognize { select(target.id) }
    let id = UUID()
    let change =
      action == .recognize || action == .copy
      ? initialCount ?? history.clipboard.board.changeCount : nil
    let task = Task { [revision] in
      defer { if command?.id == id { command = nil } }
      guard active, self.revision == revision, !Task.isCancelled else { return }
      await perform(action, on: target, index: index, copyOnly: copyOnly, change: change)
    }
    command = (id, action, task)
    return task
  }

  func act(_ action: Action, on row: HistoryRow?, copyOnly: Bool = false, initialCount: Int? = nil)
    async
  {
    guard !Task.isCancelled else { return }
    let task = submit(action, on: row, copyOnly: copyOnly, initialCount: initialCount)
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
      Task { @MainActor [weak self] in
        guard let self, let command, command.task == task, command.action.isRead else { return }
        self.command = nil
      }
    }
  }

  private func perform(
    _ action: Action, on row: HistoryRow, index: Int, copyOnly: Bool, change: Int?
  ) async {
    let id = row.id
    failure = nil
    if action == .discard {
      guard canDiscard(row) else { return }
      discardRequest = nil
    }
    if row.unavailable && action != .star && action != .discard {
      failure = HistoryError.unavailable
      return
    }
    let started = revision
    do {
      @MainActor func readClip() async throws -> Clip {
        let clip = try await history.store.clip(row.id)
        guard active, revision == started, !Task.isCancelled else { throw CancellationError() }
        return clip
      }
      switch action {
      case .review, .recognize:
        guard row.kind.isImage || (action == .review && row.kind == .text) else { return }
        let historyRevision = history.revision
        let clip = try await readClip()
        let text: String
        if clip.kind == .text {
          text = try await Task.detached(priority: .userInitiated) {
            guard let body = clip.text else { throw HistoryError.invalidText }
            return body
          }.value
        } else {
          text = try await imageText(clip)
        }
        guard active, revision == started, selected == row.id, !Task.isCancelled else { return }
        if action == .review {
          onReview(text, row.format == .json, clip.canRecord)
          return
        }
        guard history.clipboard.board.changeCount == change else { throw ClipboardError.changed }
        var result = Clip.text(text)
        result.canRecord = clip.canRecord
        try history.clipboard.copy(
          result, record: clip.canRecord && history.revision == historyRevision)
        command = nil
        onTextCopied(text, clip.canRecord)
        dismiss()
        onDelivered()
      case .edit:
        guard row.kind.isImage else { return }
        let clip = try await readClip()
        command = nil
        dismiss()
        onEditImage(clip)
      case .save:
        guard row.kind.isImage else { return }
        let clip = try await readClip()
        command = nil
        dismiss()
        NSApp.activate(ignoringOtherApps: true)
        do {
          _ = try await pins.saves.perform { try await ImageOutput.save(clip.data) }
        } catch { notify(error.localizedDescription) }
      case .pin:
        guard row.kind.isImage else { return }
        let clip = try await readClip()
        try pins.pin(clip)
        command = nil
        dismiss()
      case .copy:
        let clip = try await readClip()
        guard change == history.clipboard.board.changeCount else { throw ClipboardError.changed }
        try history.clipboard.copy(clip)
        let target = copyOnly ? nil : destination
        let written = history.clipboard.ownChange
        // Closing the window invalidates pending reads, but not a committed smart paste.
        command = nil
        dismiss()
        onDelivered()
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
        if let i = directory?.firstIndex(where: { $0.id == row.id }) { directory?[i].star.toggle() }
        refreshSearch(preferred: selected, fallbackIndex: revision == started ? index : 0)
      case .discard:
        try await history.store.discardUnavailable(row)
        if active {
          discardStale(id)
          failure = nil
          refreshSearch(preferred: selected, fallbackIndex: revision == started ? index : 0)
        }
      case .remove:
        await history.flush()
        guard active, revision == started else { return }
        let operation = Task { try await history.store.remove(row) }
        removal = operation
        defer { removal = nil }
        let removed = try await operation.value
        guard let original = removeFromSnapshot(id) else { return }
        undoItem = (removed, row, original)
        refreshSearch(preferred: selected, fallbackIndex: revision == started ? index : 0)
      }
    } catch is CancellationError {
      return
    } catch HistoryError.missing {
      if active, revision == started, !Task.isCancelled { discardStale(id) }
    } catch HistoryError.unavailable {
      if active, revision == started, !Task.isCancelled {
        if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].unavailable = true }
        if let i = results.firstIndex(where: { $0.id == id }) { results[i].unavailable = true }
        failure = HistoryError.unavailable
      }
    } catch {
      if active, revision == started, !Task.isCancelled { self.failure = error }
    }
  }
  // In paged mode the directory owns the snapshot order. A ranked page may omit the row.
  private func removeFromSnapshot(_ id: String) -> Int? {
    guard active else { return nil }
    let original: Int
    if directory != nil {
      guard let index = directory?.firstIndex(where: { $0.id == id }) else { return nil }
      original = index
      directory?.remove(at: index)
      rows.removeAll { $0.id == id }
    } else {
      guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
      original = index
      rows.remove(at: index)
    }
    thumbnails.removeAllObjects()
    return original
  }

  func discardStale(_ id: String) {
    guard let original = removeFromSnapshot(id) else { return }
    refinement = nil
    if let index = undoItem?.index, original < index { undoItem?.index = index - 1 }
    if discardRequest?.id == id { discardRequest = nil }
    matches[id] = nil
    results.removeAll { $0.id == id }
    if selected == id { selected = nil }
    if results.isEmpty && hasMore { extendPage() }
    failure = HistoryError.missing
  }
  @discardableResult func submitUndo() -> Task<Void, Never> {
    guard let entry = undoItem?.entry, beginCommand() else { return Task {} }
    discardRequest = nil
    undoing = true
    return Task {
      defer { undoing = false }
      do {
        try await history.store.restore(entry)
        guard active, let undoItem else { return }
        self.undoItem = nil
        failure = nil
        // Keep the panel snapshot stable until the next open, including keyboard shortcuts.
        if directory != nil {
          directory?.insert(HistoryKey(undoItem.row), at: undoItem.index)
        } else {
          rows.insert(undoItem.row, at: undoItem.index)
        }
        refreshSearch(preferred: undoItem.row.id)
      } catch {
        if active { self.failure = error }
      }
    }
  }

  func undo() async { await submitUndo().value }
}
