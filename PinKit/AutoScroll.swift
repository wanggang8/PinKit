import Combine
import Foundation

enum ScrollDirection: Int, Sendable {
  case up = -1
  case down = 1
}

@MainActor
final class AutoScroll: ObservableObject {
  enum State {
    case unavailable, manual, running, paused, stalled, permission, blocked, covered, ended

    var canToggle: Bool { self != .unavailable && self != .ended }
  }

  @Published private(set) var state = State.unavailable
  private(set) var direction: ScrollDirection?
  private(set) var requested: ScrollDirection = .down
  private(set) var lastPost: ContinuousClock.Instant?
  private var waitingForMotion = false
  var stepToSettle: ContinuousClock.Instant? { waitingForMotion ? lastPost : nil }
  var post: ((ScrollDirection) throws -> Void)?
  var onInterrupt: (Error) -> Void = { _ in }
  private var height = 0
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
    case .tooFast:
      stop(.unavailable)
    case .reversed:
      stop(.paused)
    case .ready, .down, .up:
      if status != .ready { direction = status == .up ? .up : .down }
      if state == .running {
        if let direction, direction != requested {
          stop(.paused)
        } else if grew, status != .ready, let lastPost, receivedAt > lastPost {
          waitingForMotion = false
          schedule(after: max(.zero, ContinuousClock.now.duration(to: receivedAt + settle)))
        }
      } else if state != .manual && (grew || state == .unavailable) {
        state = .manual
      }
    }
  }

  func toggle(_ choice: ScrollDirection? = nil) {
    guard state.canToggle else { return }
    if state == .running {
      stop(.paused)
    } else {
      if let direction, let choice, choice != direction { return }
      requested = direction ?? choice ?? requested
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
    waitingForMotion = false
    state = reason
  }

  // A still window may never produce another frame, even at the bottom of a document.
  private func schedule(after delay: Duration) {
    pending?.cancel()
    pending = Task { [weak self, timeout] in
      do {
        try await Task.sleep(for: delay)
        try Task.checkCancellation()
        guard let direction = self?.requested else { return }
        self?.waitingForMotion = true
        self?.lastPost = .now
        try self?.post?(direction)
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
