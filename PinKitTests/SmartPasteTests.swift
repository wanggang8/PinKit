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

extension SmartPasteTests {
  func testWebPasteRequiresExplicitOptInAndRechecksBeforePosting() async throws {
    enum Mode: CaseIterable {
      case allowed, permission, revoked, secure, caret, length, window, changedClipboard, disabled,
        failed
    }
    for mode in Mode.allCases {
      try await exercise { history, board, defaults in
        let smart = history.smartPaste
        var field = target()
        field.write = .shortcut(characterCount: 7)
        smart.inspect = { _ in field }
        smart.enabled = true
        smart.canPost = { true }
        let initial = await smart.prepare(for: source)
        XCTAssertNil(initial)
        smart.webPaste = true
        XCTAssertTrue(SmartPaste(defaults: defaults).webPaste)
        var events: [pid_t] = []
        smart.postPaste = { pid in
          events.append(pid)
          return mode != .failed
        }
        smart.canPost = { mode != .permission }
        let prepared = await smart.prepare(for: source)
        if mode == .permission {
          XCTAssertNil(prepared)
          return
        }
        let destination = try XCTUnwrap(prepared)
        try history.clipboard.copy(.text("safe"))
        let change = board.changeCount
        switch mode {
        case .revoked: smart.canPost = { false }
        case .secure: smart.secureInput = { true }
        case .caret:
          var moved = target(cursor: 1)
          moved.write = .shortcut(characterCount: 7)
          smart.inspect = { _ in moved }
        case .length:
          var edited = field
          edited.write = .shortcut(characterCount: 10)
          smart.inspect = { _ in edited }
        case .window: smart.inspect = { [self] _ in target(window: 14) }
        case .changedClipboard: board.external("new")
        case .disabled:
          smart.webPaste = false
          smart.webPaste = true
        default: break
        }
        let outcome = await smart.deliver(
          "safe", to: destination, clipboard: history.clipboard, change: change)
        XCTAssertEqual(events, mode == .allowed || mode == .failed ? [source.pid] : [])
        XCTAssertEqual(outcome == .requested, mode == .allowed)
        XCTAssertEqual(board.reads, 0)
      }
    }
  }

  func testWebPasteNeverUsesTheSystemClipboardForLocalBoard() async throws {
    try await exercise { history, _, _ in
      let smart = history.smartPaste
      smart.enabled = true
      smart.webPaste = true
      smart.canPost = { true }
      smart.postPaste = { _ in
        XCTFail("unexpected key")
        return true
      }
      var field = target()
      field.write = .shortcut(characterCount: 5)
      smart.inspect = { _ in field }
      let destination = await smart.prepare(for: source)
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      let clipboard = Clipboard(board)
      try clipboard.copy(.text("test"))
      let outcome = await smart.deliver(
        "test", to: try XCTUnwrap(destination), clipboard: clipboard, change: board.changeCount)
      XCTAssertEqual(outcome, .copied)
    }
  }
}

extension SmartPasteTests {
  func testUpgradePreservesSmartPasteAndLeavesKeyboardCompatibilityOff() async throws {
    try await exercise { _, board, defaults in
      defaults.set(true, forKey: "smartPaste")
      let restored = SmartPaste(defaults: defaults)
      XCTAssertTrue(restored.enabled)
      XCTAssertFalse(restored.webPaste)
      restored.frontmost = { [source] in source }
      restored.secureInput = { false }
      restored.trusted = { true }
      restored.allowsTarget = { _ in true }
      var field = target()
      field.write = .shortcut(characterCount: 8)
      restored.inspect = { _ in field }
      var reason: SmartPaste.CopyReason?
      let initial = await restored.prepare(for: source) { reason = $0 }
      XCTAssertNil(initial)
      XCTAssertEqual(reason, .webDisabled)
      restored.webPaste = true
      restored.canPost = { false }
      let denied = await restored.prepare(for: source) { reason = $0 }
      XCTAssertNil(denied)
      XCTAssertEqual(reason, .eventsDenied)
      restored.canPost = { true }
      let allowed = await restored.prepare(for: source)
      XCTAssertNotNil(allowed)
      XCTAssertEqual(board.writes, 0)
    }
  }

  func testReplacingRecognitionWithSmartPasteCommitsOnceAfterClosing() async throws {
    for copyOnly in [false, true] {
      try await exercise { history, board, _ in
        let paste = history.smartPaste
        paste.enabled = true
        let model = HistoryModel(history: history, pins: PinBoard(clipboard: history.clipboard))
        defer { model.close() }
        try await history.store.record(.text("new choice"))
        try await history.store.record(sampleClip())
        await model.load()
        let text = try XCTUnwrap(model.results.last)
        model.destination = await paste.prepare(for: source)
        XCTAssertNotNil(model.destination)
        var reply: CheckedContinuation<String, Never>?
        var calls = [String]()
        model.imageText = { _ in await withCheckedContinuation { reply = $0 } }
        model.dismiss = { [weak model] in
          calls.append("close")
          model?.close()
        }
        paste.insert = { _, value in
          calls.append(value)
          XCTAssertEqual(board.text, value)
          return .success
        }
        let old = model.submit(.recognize, on: model.current)
        try await waitUntil { reply != nil }
        await model.submit(.copy, on: text, copyOnly: copyOnly).value
        reply?.resume(returning: "old choice")
        await old.value
        XCTAssertEqual(calls, copyOnly ? ["close"] : ["close", "new choice"])
        XCTAssertEqual(board.text, "new choice")
        XCTAssertEqual(board.writes, 1)
      }
    }
  }
}
