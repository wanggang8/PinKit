import AppKit
import XCTest

@testable import PinKit

@MainActor final class HistoryWriteBufferTests: XCTestCase {
  private func withService(
    _ limits: HistoryWriteBuffer.Limits,
    run: (HistoryService) async throws -> Void
  ) async throws {
    let name = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    let service = HistoryService(
      defaults: defaults, clipboard: Clipboard(TestBoard()),
      store: HistoryStore(url: nil), writeLimits: limits)
    defer {
      service.stop()
      defaults.removePersistentDomain(forName: name)
    }
    service.policy = HistoryPolicy(captures: true, copies: true)
    try await run(service)
  }

  private func assertDrained(_ service: HistoryService) {
    XCTAssertFalse(service.hasPendingWrites)
    XCTAssertEqual(service.writes.memoryBytes, 0)
    XCTAssertEqual(service.writes.stagingBytes, 0)
    XCTAssertEqual(service.writes.temporaryBytes, 0)
  }

  func testSpilledContentPreservesBytesMetadataAndQueueOrder() async throws {
    try await withService(.init(memory: 524288, temporary: 1_048_576, count: 8)) { service in
      let first = Clip.text(String(repeating: "x", count: 524288))
      var second = Clip.text(String(repeating: "文🧭\0", count: 55000))
      second.source = "org.example.test"
      service.record(first)
      service.record(second)
      XCTAssertEqual(service.writes.memoryBytes, first.data.count)
      XCTAssertEqual(service.writes.temporaryBytes, second.data.count)
      await service.flush()
      assertDrained(service)
      XCTAssertNil(service.issue)
      let rows = try await service.store.list()
      XCTAssertEqual(rows.count, 2)
      let stored = try await service.store.clip(rows[0].id)
      XCTAssertEqual(stored.data, second.data)
      XCTAssertEqual(stored.source, second.source)
      XCTAssertEqual(
        stored.created.timeIntervalSince1970, second.created.timeIntervalSince1970,
        accuracy: 0.00001)
      let previous = try await service.store.clip(rows[1].id)
      XCTAssertEqual(previous.data, first.data)
    }
  }

  func testOverflowReportsTheRejectedCopyWithoutLosingAcceptedItems() async throws {
    try await withService(.init(memory: 8, temporary: 8, count: 5)) { service in
      var failures = [String]()
      service.onFailure = { failures.append($0) }
      service.record(.text("12345678"))
      service.record(.text("12345679"))
      service.record(.text("reject"))
      XCTAssertEqual(service.writes.count, 2)
      XCTAssertEqual(failures.count, 1)
      await service.flush()
      assertDrained(service)
      XCTAssertTrue(service.issue?.contains(HistoryWriteError.full.localizedDescription) == true)
      let rows = try await service.store.list()
      XCTAssertEqual(rows.map(\.title), ["12345679", "12345678"])
      service.record(.text("valid"))
      await service.flush()
      XCTAssertNil(service.issue)
    }
  }

  func testPauseAndClearCancelTransfersAndDoNotRepopulateHistory() async throws {
    try await withService(.init(memory: 2_097_152, temporary: 4_194_304, count: 5)) { service in
      for pause in [true, false] {
        service.record(.text(String(repeating: "x", count: 2_097_152)))
        service.record(.text(String(repeating: "a", count: 2_097_152)))
        XCTAssertGreaterThan(service.writes.temporaryBytes, 0)
        if pause { service.policy.paused = true } else { await service.clear() }
        await service.flush()
        assertDrained(service)
        let rows = try await service.store.list()
        XCTAssertTrue(rows.isEmpty)
        service.policy.paused = false
      }
    }
  }

  func testDeniedInputsNeverEnterTemporaryStorageAndSingletonCanExceedMemoryTarget() async throws {
    try await withService(.init(memory: 50, temporary: 100, count: 8)) { service in
      var secret = Clip.text("protected")
      secret.canRecord = false
      let big = Clip.text(String(repeating: "b", count: 500))
      service.record(big)
      service.record(secret)
      XCTAssertEqual(service.writes.count, 1)
      XCTAssertEqual(service.writes.temporaryBytes, 0)
      await service.flush()
      let rows = try await service.store.list()
      XCTAssertEqual(rows.count, 1)
      assertDrained(service)
    }
  }
}
