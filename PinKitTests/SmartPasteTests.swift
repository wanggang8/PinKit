import AppKit
import XCTest

@testable import PinKit

@MainActor final class SmartPasteTests: XCTestCase {
  private let source = SmartPaste.Application(pid: 70_123, bundleID: "test.editor")
  private func target(window: pid_t = 10, field: pid_t = 11, cursor: Int = 2) -> PasteTarget {
    PasteTarget(
      window: AXUIElementCreateApplication(window), field: AXUIElementCreateApplication(field),
      selection: NSRange(location: cursor, length: 0))
  }

  private func exercise(
    _ run: @MainActor (HistoryService, TestBoard, UserDefaults) async throws -> Void
  ) async throws {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let board = TestBoard()
    let history = HistoryService(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    defer {
      history.stop()
      defaults.removePersistentDomain(forName: id)
    }
    let paste = history.smartPaste
    paste.frontmost = { [source] in source }
    paste.trusted = { true }
    paste.allowsTarget = { _ in true }
    paste.secureInput = { false }
    let field = target()
    paste.inspect = { _ in field }
    paste.insert = { _, _ in
      XCTFail("Unexpected insertion")
      return .failure
    }
    try await run(history, board, defaults)
  }

  func testOptInIsIndependentAndDoesNotReadClipboardOrProbeWhenOff() async throws {
    try await exercise { history, board, defaults in
      let paste = history.smartPaste
      paste.inspect = { _ in
        XCTFail("Unexpected field access")
        return nil
      }
      paste.trusted = {
        XCTFail("Unexpected permission access")
        return false
      }
      XCTAssertFalse(paste.enabled)
      let before = await paste.prepare(for: source)
      XCTAssertNil(before)
      paste.enabled = true
      XCTAssertTrue(SmartPaste(defaults: defaults).enabled)
      XCTAssertFalse(history.policy.enabled)
      XCTAssertFalse(history.policy.observes)
      let own = SmartPaste.Application(
        pid: ProcessInfo.processInfo.processIdentifier, bundleID: "test")
      paste.frontmost = { own }
      let local = await paste.prepare(for: own)
      XCTAssertNil(local)
      paste.frontmost = { [source] in source }
      paste.trusted = { false }
      let unauthorized = await paste.prepare(for: source)
      XCTAssertNil(unauthorized)
      paste.trusted = { true }
      paste.allowsTarget = { _ in true }
      paste.secureInput = { true }
      let secure = await paste.prepare(for: source)
      XCTAssertNil(secure)
      for id in [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable", "",
      ] {
        XCTAssertFalse(SmartPaste.supports(id))
      }
      XCTAssertEqual(board.reads, 0)
      XCTAssertEqual(board.writes, 0)
    }
  }

  func testChangedTargetOrClipboardNeverReceivesText() async throws {
    enum Change: CaseIterable {
      case app, window, field, caret, permission, targetAccess, secure, unknown, clipboard,
        newSession, disabled,
        cleared
    }
    for change in Change.allCases {
      try await exercise { history, board, _ in
        let paste = history.smartPaste
        paste.enabled = true
        let original = await paste.prepare(for: source)
        let verified = try XCTUnwrap(original)
        try history.clipboard.copy(.text("test"))
        let version = board.changeCount
        paste.inspect = { [self] _ in
          switch change {
          case .app: paste.frontmost = { nil }
          case .window: return target(window: 12)
          case .field: return target(field: 20)
          case .caret: return target(cursor: 5)
          case .permission: paste.trusted = { false }
          case .targetAccess: paste.allowsTarget = { _ in false }
          case .secure: paste.secureInput = { true }
          case .unknown: return nil
          case .clipboard: board.external("new")
          case .newSession: paste.invalidate()
          case .disabled:
            paste.enabled = false
            paste.enabled = true
          case .cleared: await history.clear()
          }
          return verified.field
        }
        let result = await paste.deliver(
          "test", to: verified, clipboard: history.clipboard, change: version)
        XCTAssertTrue(result == .copied || result == .cancelled, "\(change)")
        XCTAssertEqual(board.text, change == .clipboard ? "new" : "test")
        paste.inspect = { _ in nil }
      }
    }
  }

  func testHistoryDeliveryOrderAndCopyOnlyPaths() async throws {
    enum Mode: CaseIterable { case text, option, image, rejected, unknown, failed, timeout }
    for mode in Mode.allCases {
      try await exercise { history, board, _ in
        let paste = history.smartPaste
        paste.enabled = true
        let model = HistoryModel(history: history, pins: PinBoard(clipboard: history.clipboard))
        defer { model.close() }
        let clip = mode == .image ? try sampleClip() : Clip.text("MBH")
        try await history.store.record(clip)
        await model.load()
        if mode == .unknown { paste.inspect = { _ in nil } }
        model.destination = await paste.prepare(for: source)
        XCTAssertEqual(model.willPaste(model.current), mode != .image && mode != .unknown)
        var closed = false
        var attempts = 0
        var feedback = 0
        model.dismiss = { [weak model] in
          closed = true
          model?.close()
        }
        model.notify = { _ in feedback += 1 }
        paste.insert = { field, text in
          XCTAssertTrue(closed)
          XCTAssertEqual(board.text, "MBH")
          XCTAssertEqual(text, "MBH")
          attempts += 1
          return mode == .failed ? .failure : mode == .timeout ? .cannotComplete : .success
        }
        board.rejectWrites = mode == .rejected
        await model.act(.copy, on: model.current, copyOnly: mode == .option)
        XCTAssertEqual(closed, mode != .rejected)
        XCTAssertEqual(board.writes, 1)
        XCTAssertEqual(attempts, [.text, .failed, .timeout].contains(mode) ? 1 : 0)
        XCTAssertEqual(feedback, [.failed, .timeout].contains(mode) ? 1 : 0)
        XCTAssertEqual(model.error != nil, mode == .rejected)
      }
    }
  }
}

extension SmartPasteTests {
  func testPermissionAndTargetHintsNeverEnableWriting() async throws {
    try await exercise { history, board, _ in
      let paste = history.smartPaste
      paste.enabled = true
      paste.trusted = { false }
      XCTAssertEqual(paste.copyReason(for: source), .permission)
      paste.trusted = { true }
      paste.allowsTarget = { _ in false }
      XCTAssertEqual(paste.copyReason(for: source), .target)
      paste.secureInput = { true }
      XCTAssertEqual(paste.copyReason(for: source), .unavailable)
      XCTAssertEqual(board.writes, 0)
    }
  }
}
