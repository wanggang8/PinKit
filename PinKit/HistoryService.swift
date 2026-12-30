import AppKit
import Combine

struct HistoryPolicy: Codable, Equatable {
  var captures = false
  var copies = false { didSet { if !copies { external = false } } }
  var external = false
  var rapid: Bool?
  var files: Bool?
  var screenshotSearch: Bool?
  var limits: HistoryLimits?
  var paused = false
  var excluded = ""

  static func loadLimits(_ defaults: UserDefaults) -> HistoryLimits {
    guard let data = defaults.data(forKey: "historyPolicy"),
      let value = try? JSONDecoder().decode(Self.self, from: data).limits, value.valid
    else { return HistoryLimits() }
    return value
  }

  var enabled: Bool { captures || copies }
  var observes: Bool { !paused && external && copies }
  var exclusions: Set<String> {
    Set(
      excluded.lowercased().split(whereSeparator: { $0 == "," || $0.isWhitespace || $0 == "，" })
        .map(String.init))
  }
  func accepts(_ clip: Clip) -> Bool {
    clip.canRecord && !paused && (clip.kind != .files || files == true)
      && (clip.kind == .capture ? captures : copies)
  }
}

@MainActor final class HistoryService: NSObject, ObservableObject {
  #if DEBUG
    var optionFrames: [String: CGRect] = [:]
  #endif
  let store: HistoryStore
  let clipboard: Clipboard
  let smartPaste: SmartPaste
  private let defaults: UserDefaults
  private var timer: Timer?
  private var count = 0
  private var burstUntil: ContinuousClock.Instant?
  private static let rapidInterval = 0.065
  private var conversion: Task<Void, Never>?
  let writes: HistoryWriteBuffer
  private var writeSequence: UInt64 = 0
  private var lastWriteFailure: UInt64 = 0
  private var sleeping = false
  private var indexing: Task<Void, Never>?
  private var indexQueue = [String]()
  private let recognizer = TextRecognizer()
  var limits: HistoryLimits { policy.limits ?? HistoryLimits() }

  func setLimits(_ limits: HistoryLimits) async throws {
    await flush()
    try await store.configure(limits)
    policy.limits = limits
  }

  private func enqueueRecognition(_ id: String) {
    if !indexQueue.contains(id) { indexQueue.append(id) }
    guard indexing == nil else { return }
    indexing = Task(priority: .utility) { [weak self] in
      guard let self else { return }
      defer { if !Task.isCancelled { indexing = nil } }
      while !indexQueue.isEmpty && !Task.isCancelled {
        let id = indexQueue.removeFirst()
        do {
          let clip = try await store.clip(id)
          guard clip.kind == .capture && clip.recognized == nil else { continue }
          let text = try await recognizer.recognize(clip)
          try Task.checkCancellation()
          try await store.indexCapture(id, text: text)
        } catch is CancellationError { return } catch HistoryError.missing {
          continue
        } catch UtilityError.noText { continue } catch {
          if !Task.isCancelled { problem = { tr("截图索引失败。%@", error.localizedDescription) } }
        }
      }
    }
  }

  private func stopIndexing() {
    indexing?.cancel()
    indexing = nil
    indexQueue.removeAll()
  }
  private(set) var revision: UInt64 = 0
  var onClear: () -> Void = {}
  var onFailure: (String) -> Void = { _ in }
  var hasPendingWrites: Bool { conversion != nil || !writes.isEmpty }
  @Published private var problem: (() -> String)? {
    didSet { if let issue, issue != oldValue?() { onFailure(issue) } }
  }
  var issue: String? { problem?() }
  @Published var restricted = false
  @Published var policy: HistoryPolicy {
    didSet {
      guard policy != oldValue else { return }
      do { defaults.set(try JSONEncoder().encode(policy), forKey: "historyPolicy") } catch {
        problem = { error.localizedDescription }
      }
      var previous = oldValue
      previous.rapid = policy.rapid
      previous.limits = policy.limits
      if previous == policy, timer == nil || canObserve {
        if let timer {
          burstUntil = nil
          scheduleCheck(timer)
        }
        return
      }
      cancelWrites()
      configureObservation()
    }
  }

  init(
    defaults: UserDefaults, clipboard: Clipboard, store: HistoryStore,
    writeLimits: HistoryWriteBuffer.Limits = .init()
  ) {
    writes = HistoryWriteBuffer(limits: writeLimits)
    self.store = store
    self.defaults = defaults
    smartPaste = SmartPaste(defaults: defaults)
    self.clipboard = clipboard
    if let data = defaults.data(forKey: "historyPolicy") {
      do { policy = try JSONDecoder().decode(HistoryPolicy.self, from: data) } catch {
        policy = HistoryPolicy()
        problem = { tr("历史偏好无法读取，记录已关闭。") }
      }
    } else {
      policy = HistoryPolicy()
    }
    super.init()
    clipboard.onCopy = { [weak self] in self?.record($0) }
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(
      self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
    center.addObserver(
      self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
    configureObservation()
  }

  @objc private func sleep() {
    smartPaste.invalidate()
    sleeping = true
    configureObservation()
  }
  @objc private func wake() {
    sleeping = false
    configureObservation()
  }

  private var canObserve: Bool {
    if #available(macOS 15.4, *), clipboard.board.name == .general {
      switch clipboard.board.accessBehavior {
      case .alwaysAllow, .default: return true
      case .alwaysDeny, .ask: return false
      @unknown default: return false
      }
    }
    return true
  }
  private func cancelConversion() {
    conversion?.cancel()
    conversion = nil
  }
  func configureObservation() {
    cancelConversion()
    timer?.invalidate()
    timer = nil
    clipboard.exclusions = policy.exclusions
    clipboard.recordFiles = policy.files == true
    restricted = false
    guard policy.observes, !sleeping else { return }
    guard canObserve else {
      restricted = true
      return
    }
    count = clipboard.board.changeCount
    burstUntil = nil
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.checkForChange()
        if let timer = self.timer, self.policy.rapid == true || self.burstUntil != nil {
          self.scheduleCheck(timer)
        }
      }
    }
    self.timer = timer
    scheduleCheck(timer)
    RunLoop.main.add(timer, forMode: .common)
  }

  private func scheduleCheck(_ timer: Timer) {
    if let deadline = burstUntil, deadline <= .now { burstUntil = nil }
    let rapid = policy.rapid == true || burstUntil != nil
    timer.tolerance = rapid ? 0.005 : 0.05
    timer.fireDate = Date(timeIntervalSinceNow: rapid ? Self.rapidInterval : timer.timeInterval)
  }

  func checkForChange() {
    guard let observation = timer else { return }
    let startedAt = revision
    guard canObserve else {
      cancelWrites()
      configureObservation()
      return
    }
    let next = clipboard.board.changeCount
    guard next != count else { return }
    count = next
    cancelConversion()
    guard next != clipboard.ownChange else { return }
    do {
      guard let item = try clipboard.snapshot(manualPin: false) else { return }
      // A pasteboard provider may run a nested event loop during a read.
      guard timer === observation, revision == startedAt else { return }
      guard canObserve else {
        cancelWrites()
        configureObservation()
        return
      }
      if policy.rapid != true {
        burstUntil = .now + .milliseconds(800)
      }
      switch item {
      case .ready(let clip): record(clip)
      case .tiff:
        conversion = Task {
          defer { if !Task.isCancelled { conversion = nil } }
          do {
            let clip = try await item.resolve()
            guard !Task.isCancelled, revision == startedAt, canObserve,
              clipboard.board.changeCount == next
            else { return }
            record(clip)
          } catch { if !Task.isCancelled { problem = { error.localizedDescription } } }
        }
      }
    } catch { problem = { error.localizedDescription } }
  }

  func record(_ clip: Clip) {
    guard policy.accepts(clip) else { return }
    writeSequence &+= 1
    let sequence = writeSequence
    do {
      try writes.enqueue(clip, diskLimit: limits.bytes) {
        [self, captures = policy.captures] prepared in
        do {
          let clip = try prepared.get()
          let id = try await store.record(clip, allowCaptures: captures)
          guard !Task.isCancelled else { return }
          if let id, clip.kind == .capture, clip.indexableCapture, policy.screenshotSearch == true {
            enqueueRecognition(id)
          }
          if sequence > lastWriteFailure { problem = nil }
        } catch is CancellationError { return } catch { writeFailed(error, sequence: sequence) }
      }
    } catch { writeFailed(error, sequence: sequence) }
  }

  private func writeFailed(_ error: Error, sequence: UInt64) {
    guard sequence >= lastWriteFailure else { return }
    lastWriteFailure = sequence
    problem = { tr("未保存到历史。%@", error.localizedDescription) }
  }

  func flush() async {
    await conversion?.value
    await writes.flush()
  }
  private func cancelWrites() {
    stopIndexing()
    cancelConversion()
    revision &+= 1
    writes.cancel()
  }

  func clear(keepingStars: Bool = false) async {
    smartPaste.invalidate()
    cancelWrites()
    if timer != nil { count = clipboard.board.changeCount }
    onClear()
    do {
      try await store.clear(keepingStars: keepingStars)
      problem = nil
    } catch { problem = { error.localizedDescription } }
  }

  func stop() {
    stopIndexing()
    smartPaste.invalidate()
    cancelConversion()
    stopObserving()
  }

  func stopObserving() {
    timer?.invalidate()
    timer = nil
    NSWorkspace.shared.notificationCenter.removeObserver(self)
  }
}
