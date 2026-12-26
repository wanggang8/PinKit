import CoreGraphics
import Foundation
import os

final class ScrollFrameBuffer: Sendable {
  typealias Frame = (image: CGImage, receivedAt: ContinuousClock.Instant)
  static let framesPerSecond: Int32 = 15
  private let latest = OSAllocatedUnfairLock<Frame?>(initialState: nil)
  let (updates, input) = AsyncThrowingStream<Void, Error>.makeStream(
    bufferingPolicy: .bufferingNewest(1))

  func submit(_ image: CGImage, receivedAt: ContinuousClock.Instant) {
    latest.withLock { $0 = (image, receivedAt) }
    input.yield()
  }

  func take(after step: ContinuousClock.Instant?) async throws -> Frame? {
    guard let first = latest.withLock({ $0?.receivedAt }) else { return nil }
    if let step, first > step {
      // Let the wheel animation settle for 1.5 frame intervals. A continuously
      // animating page must still deliver a sample within four intervals.
      let interval = Duration.seconds(1) / Int(Self.framesPerSecond)
      let deadline = first + interval * 4
      while let stamp = latest.withLock({ $0?.receivedAt }) {
        let until = min(stamp + interval * 3 / 2, deadline)
        guard until > .now else { break }
        try await Task.sleep(until: until, clock: .continuous)
      }
    }
    try Task.checkCancellation()
    return latest.withLock { value in
      defer { value = nil }
      return value
    }
  }
}
