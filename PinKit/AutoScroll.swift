import Combine
import Foundation

@MainActor
final class AutoScroll: ObservableObject {
  enum State {
    case unavailable, manual, running, paused, stalled, permission, blocked, covered, ended

    var canToggle: Bool { self != .unavailable && self != .ended }
  }

  @Published private(set) var state = State.unavailable
  var post: (() throws -> Void)?
  var onInterrupt: (Error) -> Void = { _ in }
  private var height = 0
  private var lastPost: ContinuousClock.Instant?
  private var pending: Task<Void, Never>?
  private let settle: Duration
  private let timeout: Duration

  init(settle: Duration = .milliseconds(240), timeout: Duration = .seconds(1)) {
    self.settle = settle
    self.timeout = timeout
  }

  func update(_ status: ScrollStitcher.Status, height: Int, receivedAt: ContinuousClock.Instant) {
    guard post != nil, state != .ended else { return }
    let grew = height > self.height
    self.height = height
    switch status {
    case .limit:
      end()
    case .up, .tooFast, .reversed:
      stop(.unavailable)
    case .ready, .down:
      if state == .running {
        if grew, status == .down, let lastPost, receivedAt > lastPost {
          schedule(after: settle)
        }
      } else if state != .manual && (grew || state == .unavailable) {
        state = .manual
      }
    }
  }

  func toggle() {
    guard state.canToggle else { return }
    if state == .running {
      stop(.paused)
    } else {
      state = .running
      schedule(after: .zero)
    }
  }

  func end() { stop(.ended) }

  private func stop(_ reason: State) {
    guard state != reason else { return }
    pending?.cancel()
    pending = nil
    lastPost = nil
    state = reason
  }

  // A still window may never produce another frame, even at the bottom of a document.
  private func schedule(after delay: Duration) {
    pending?.cancel()
    pending = Task { [weak self, timeout] in
      do {
        try await Task.sleep(for: delay)
        try Task.checkCancellation()
        self?.lastPost = .now
        try self?.post?()
        try await Task.sleep(for: timeout)
        try Task.checkCancellation()
        self?.stop(.stalled)
      } catch {
        guard let self, !Task.isCancelled else { return }
        switch error {
        case ScrollWheelError.permission: stop(.permission)
        case ScrollWheelError.covered: stop(.covered)
        case ScrollWheelError.blocked: stop(.blocked)
        default:
          end()
          onInterrupt(error)
        }
      }
    }
  }
}
