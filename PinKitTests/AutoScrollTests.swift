import XCTest

@testable import PinKit

@MainActor final class AutoScrollTests: XCTestCase {
  func testManualByDefaultAndOnlyDownwardGrowthEnablesAnotherStep() async throws {
    let auto = AutoScroll(settle: .milliseconds(10), timeout: .milliseconds(100))
    var posts = 0
    let first = expectation(description: "explicit start")
    let second = expectation(description: "one step after growth settles")
    let stalled = expectation(description: "stop without additional growth")
    let watch = auto.$state.sink { if $0 == .stalled { stalled.fulfill() } }
    defer { watch.cancel() }
    auto.post = { _ in
      posts += 1
      if posts == 1 { first.fulfill() }
      if posts == 2 { second.fulfill() }
    }
    auto.toggle()
    auto.update(.ready, height: 400, receivedAt: .now)
    auto.update(.down, height: 430, receivedAt: .now)
    XCTAssertEqual(auto.state, .manual)
    XCTAssertEqual(posts, 0)
    auto.toggle()
    await fulfillment(of: [first], timeout: 1)
    auto.update(.down, height: 460, receivedAt: .now)
    auto.update(.down, height: 470, receivedAt: .now)
    await fulfillment(of: [second], timeout: 1)
    auto.update(.down, height: 470, receivedAt: .now)
    await fulfillment(of: [stalled], timeout: 1)
    XCTAssertEqual(posts, 2)
    XCTAssertEqual(auto.state, .stalled)
  }

  func testUnchangedSelectionStopsEvenIfNoFrameArrives() async throws {
    let auto = AutoScroll(timeout: .milliseconds(20))
    let stalled = expectation(description: "timeout while stream is idle")
    let watch = auto.$state.sink { if $0 == .stalled { stalled.fulfill() } }
    defer { watch.cancel() }
    var posts = 0
    auto.post = { _ in posts += 1 }
    auto.update(.ready, height: 400, receivedAt: .now)
    auto.toggle()
    await fulfillment(of: [stalled], timeout: 1)
    XCTAssertEqual(posts, 1)
    auto.update(.down, height: 430, receivedAt: .now)
    XCTAssertEqual(auto.state, .manual)
  }

  func testPauseResumeAndEndCancelPendingSteps() async throws {
    let auto = AutoScroll(settle: .milliseconds(10))
    var posts = 0
    let first = expectation(description: "start")
    let resumed = expectation(description: "resume")
    auto.post = { _ in
      posts += 1
      (posts == 1 ? first : resumed).fulfill()
    }
    auto.update(.ready, height: 400, receivedAt: .now)
    auto.toggle()
    await fulfillment(of: [first], timeout: 1)
    auto.update(.down, height: 420, receivedAt: .now)
    auto.toggle()
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertEqual(posts, 1)
    XCTAssertEqual(auto.state, .paused)
    auto.toggle()
    await fulfillment(of: [resumed], timeout: 1)
    auto.update(.down, height: 440, receivedAt: .now)
    auto.end()
    auto.update(.down, height: 460, receivedAt: .now)
    auto.toggle()
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertEqual(posts, 2)
    XCTAssertEqual(auto.state, .ended)
  }

  func testGapsAndLimitsStopNewSteps() async throws {
    for status in [ScrollStitcher.Status.tooFast, .limit] {
      let auto = AutoScroll(settle: .milliseconds(10))
      let first = expectation(description: "first post")
      var posts = 0
      auto.post = { _ in
        posts += 1
        first.fulfill()
      }
      auto.update(.ready, height: 400, receivedAt: .now)
      auto.toggle()
      await fulfillment(of: [first], timeout: 1)
      auto.update(.down, height: 420, receivedAt: .now)
      auto.update(status, height: 420, receivedAt: .now)
      auto.toggle()
      try await Task.sleep(for: .milliseconds(40))
      XCTAssertEqual(posts, 1, "\(status)")
      XCTAssertEqual(auto.state, status == .limit ? .ended : .unavailable)
    }
  }

  func testRealReversalPausesUntilExplicitResumeInOriginalDirection() async throws {
    for direction in [ScrollDirection.down, .up] {
      let auto = AutoScroll(settle: .milliseconds(10))
      defer { auto.end() }
      var posts: [ScrollDirection] = []
      auto.post = { posts.append($0) }
      auto.update(.ready, height: 649, receivedAt: .now)
      auto.toggle(direction)
      try await waitUntil { !posts.isEmpty }
      auto.update(direction == .up ? .up : .down, height: 867, receivedAt: .now)
      auto.update(.reversed, height: 867, receivedAt: .now)
      XCTAssertEqual(auto.state, .paused)
      XCTAssertTrue(auto.state.canToggle)
      auto.toggle(direction == .up ? .down : .up)
      try await Task.sleep(for: .milliseconds(40))
      XCTAssertEqual(posts, [direction])
      auto.toggle()
      try await waitUntil { posts.count == 2 }
      XCTAssertEqual(posts, [direction, direction])
    }
  }

  func testManualUpwardCaptureContinuesInTheSameDirection() async throws {
    let auto = AutoScroll()
    defer { auto.end() }
    var posts: [ScrollDirection] = []
    auto.post = { posts.append($0) }
    auto.update(.ready, height: 400, receivedAt: .now)
    auto.update(.up, height: 560, receivedAt: .now)
    XCTAssertEqual(auto.state, .manual)
    XCTAssertTrue(posts.isEmpty)
    auto.toggle()
    try await waitUntil { !posts.isEmpty }
    XCTAssertEqual(posts, [.up])
  }

  func testWheelErrorsLeaveManualCaptureAvailable() async throws {
    for (error, state) in [
      (ScrollWheelError.permission, AutoScroll.State.permission), (.covered, .covered),
      (.blocked, .blocked),
    ] {
      let auto = AutoScroll()
      let attempt = expectation(description: "wheel rejected")
      auto.post = { _ in
        attempt.fulfill()
        throw error
      }
      auto.onInterrupt = { _ in XCTFail("Manual scrolling should remain available") }
      auto.update(.ready, height: 400, receivedAt: .now)
      auto.toggle()
      await fulfillment(of: [attempt], timeout: 1)
      XCTAssertEqual(auto.state, state)
      auto.update(.down, height: 440, receivedAt: .now)
      XCTAssertEqual(auto.state, .manual)
    }
  }

  func testFocusFailureEndsAutomationAndInterruptsCapture() async throws {
    let auto = AutoScroll(settle: .zero)
    let sent = expectation(description: "first post")
    let interrupted = expectation(description: "lost focus")
    var focused = true
    auto.post = { _ in
      guard focused else { throw ScrollTargetError.switched }
      sent.fulfill()
    }
    auto.onInterrupt = { error in
      XCTAssertEqual(error as? ScrollTargetError, .switched)
      interrupted.fulfill()
    }
    auto.update(.ready, height: 400, receivedAt: .now)
    auto.toggle()
    await fulfillment(of: [sent], timeout: 1)
    focused = false
    auto.update(.down, height: 440, receivedAt: .now)
    await fulfillment(of: [interrupted], timeout: 1)
    XCTAssertEqual(auto.state, .ended)
  }

  func testDelayedFramesCannotAdvanceAndManualRecoveryCanRestart() async throws {
    let auto = AutoScroll(settle: .milliseconds(10), timeout: .milliseconds(60))
    let first = expectation(description: "first scroll")
    let restarted = expectation(description: "resumed after overlap recovered")
    let stalled = expectation(description: "old growth did not advance")
    let watch = auto.$state.sink { if $0 == .stalled { stalled.fulfill() } }
    defer { watch.cancel() }
    var posts = 0
    auto.post = { _ in
      posts += 1
      (posts == 1 ? first : restarted).fulfill()
    }
    auto.update(.ready, height: 400, receivedAt: .now)
    let buffered = ContinuousClock.now
    auto.toggle()
    await fulfillment(of: [first], timeout: 1)
    auto.update(.down, height: 450, receivedAt: buffered)
    await fulfillment(of: [stalled], timeout: 1)
    XCTAssertEqual(posts, 1)
    auto.update(.tooFast, height: 450, receivedAt: .now)
    XCTAssertFalse(auto.state.canToggle)
    auto.update(.down, height: 450, receivedAt: .now)
    XCTAssertEqual(auto.state, .manual)
    auto.toggle()
    await fulfillment(of: [restarted], timeout: 1)
    auto.end()
    XCTAssertEqual(posts, 2)
  }
}
