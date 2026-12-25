import AppKit
import Carbon.HIToolbox
import XCTest

@testable import PinKit

@MainActor
func sendHotKeyEvent(id: UInt32, kind: Int) throws {
  var ref: EventRef?
  XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), 0, 0, &ref), noErr)
  let e = try XCTUnwrap(ref)
  defer { ReleaseEvent(e) }
  var hotKey = EventHotKeyID(signature: 0x5049_4E4B, id: id)
  XCTAssertEqual(
    SetEventParameter(
      e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
      MemoryLayout<EventHotKeyID>.size, &hotKey), noErr)
  XCTAssertEqual(SendEventToEventTarget(e, GetApplicationEventTarget()), noErr)
}

final class ShortcutTests: XCTestCase {
  func testRejectsUnmodifiedAndEditingShortcuts() {
    XCTAssertThrowsError(try Shortcut(code: 0, flags: [], key: "a"))
    XCTAssertThrowsError(try Shortcut(code: 8, flags: .command, key: "c"))
    XCTAssertThrowsError(try Shortcut(code: 6, flags: [.command, .shift], key: "z"))
  }

  func testShortcutRoundTrip() throws {
    let key = try Shortcut(code: 0, flags: [.control, .shift], key: "a")
    XCTAssertEqual(key.label, "⌃⇧A")
    let data = try JSONEncoder().encode(key)
    XCTAssertEqual(try JSONDecoder().decode(Shortcut.self, from: data), key)
  }
}

extension ShortcutTests {
  @MainActor
  func testTemporaryRegistrationAndClear() throws {
    let key = try Shortcut(code: 26, flags: [.command, .shift, .option, .control], key: "7")
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let prefs = Preferences(defaults: defaults)
    defer { prefs.shortcut.stop() }
    prefs.update(key, for: .capture)
    XCTAssertNil(prefs.message)
    XCTAssertEqual(prefs.shortcut.active(.capture), key)
    prefs.shortcut.stop()
    let restored = Preferences(defaults: defaults)
    restored.registerShortcuts()
    defer { restored.shortcut.stop() }
    XCTAssertEqual(restored.shortcut.active(.capture), key)
    restored.update(nil, for: .capture)
    XCTAssertNil(restored.shortcut.active(.capture))
    XCTAssertNil(restored.bindings[.capture])
    XCTAssertNil(defaults.data(forKey: "captureKey"))
  }
}

extension ShortcutTests {
  @MainActor func testRegistrationConflictKeepsPreviousShortcut() throws {
    let initial = try Shortcut(code: 28, flags: [.command, .control, .shift, .option], key: "8")
    let conflict = try Shortcut(code: 25, flags: [.command, .control, .shift, .option], key: "9")
    var reserved: EventHotKeyRef?
    let code = RegisterEventHotKey(
      conflict.code, conflict.modifiers,
      EventHotKeyID(signature: 0x5445_5354, id: 900), GetApplicationEventTarget(),
      OptionBits(kEventHotKeyExclusive), &reserved)
    guard code == noErr, let reserved else {
      throw XCTSkip("Test combination unavailable: \(code)")
    }
    defer { UnregisterEventHotKey(reserved) }
    let shortcut = GlobalShortcut()
    defer { shortcut.stop() }
    try shortcut.set(initial, for: .capture)
    XCTAssertThrowsError(try shortcut.set(conflict, for: .capture))
    XCTAssertEqual(shortcut.active(.capture), initial)
  }
}

extension ShortcutTests {
  @MainActor func testWindowRecordingAndCarbonDispatch() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let prefs = Preferences(defaults: defaults)
    let window = SettingsWindow(prefs)
    defer {
      window.close()
      prefs.shortcut.stop()
      defaults.removeObject(forKey: "captureKey")
    }
    var received: [Command] = []
    prefs.shortcut.onPress = { received.append($0) }
    prefs.recording = .capture
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.control, .shift, .option, .command],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "7",
        charactersIgnoringModifiers: "7", isARepeat: false, keyCode: 26))
    window.sendEvent(event)
    let key = try XCTUnwrap(prefs.shortcut.active(.capture), prefs.message ?? "")
    XCTAssertNil(prefs.recording)
    prefs.update(key, for: .pin)
    XCTAssertNotNil(prefs.message)
    XCTAssertNil(prefs.shortcut.active(.pin))
    for kind in [
      kEventHotKeyPressed, kEventHotKeyPressed, kEventHotKeyReleased, kEventHotKeyPressed,
      kEventHotKeyReleased,
    ] {
      try sendHotKeyEvent(id: 1, kind: kind)
    }
    XCTAssertEqual(received, [.capture, .capture])
  }
}

extension ShortcutTests {
  @MainActor func testReadsFirstBuildPreferencesWithoutEnablingHistory() throws {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let board = NSPasteboard.withUniqueName()
    let key = try Shortcut(code: 26, flags: [.control, .shift, .option, .command], key: "7")
    let saved = try JSONEncoder().encode(key)
    defaults.set(saved, forKey: "captureKey")
    defaults.set(true, forKey: "quickCopy")
    let prefs = Preferences(defaults: defaults, clipboard: Clipboard(board))
    defer {
      prefs.shortcut.stop()
      prefs.history.stop()
      defaults.removePersistentDomain(forName: id)
      board.releaseGlobally()
    }
    prefs.registerShortcuts()
    XCTAssertTrue(prefs.quick)
    XCTAssertEqual(prefs.shortcut.active(.capture), key)
    XCTAssertEqual(defaults.data(forKey: "captureKey"), saved)
    XCTAssertEqual(prefs.bindings.count, 2)
    XCTAssertEqual(prefs.bindings[.history]?.label, "⇧⌘1")
    XCTAssertFalse(prefs.history.policy.enabled)
    XCTAssertFalse(prefs.history.policy.observes)
  }
}

extension ShortcutTests {
  @MainActor func testCancelTabAndClearWhileRecording() throws {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let prefs = Preferences(defaults: defaults)
    let window = SettingsWindow(prefs)
    defer {
      window.close()
      prefs.shortcut.stop()
      prefs.history.stop()
      defaults.removePersistentDomain(forName: id)
    }
    let key = try Shortcut(code: 26, flags: [.command, .control, .option, .shift], key: "7")
    prefs.update(key, for: .capture)
    func press(_ code: Int, _ value: String) throws {
      prefs.recording = .capture
      window.sendEvent(
        try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: value,
            charactersIgnoringModifiers: value, isARepeat: false, keyCode: UInt16(code))))
      XCTAssertNil(prefs.recording)
    }
    try press(kVK_Escape, "\u{1B}")
    XCTAssertEqual(prefs.shortcut.active(.capture), key)
    try press(kVK_Tab, "\t")
    XCTAssertEqual(prefs.shortcut.active(.capture), key)
    try press(kVK_Delete, "\u{7F}")
    XCTAssertNil(prefs.shortcut.active(.capture))
    XCTAssertNil(defaults.data(forKey: "captureKey"))
  }
}

extension ShortcutTests {
  @MainActor func testRestartWithOccupiedShortcutAndResetKeepsHistory() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = HistoryStore(url: nil)
    let prefs = Preferences(defaults: defaults, clipboard: Clipboard(TestBoard()), store: store)
    defer {
      prefs.shortcut.stop()
      prefs.history.stop()
    }
    let key = try Shortcut(code: 26, flags: [.command, .control, .shift, .option], key: "7")
    prefs.update(key, for: .capture)
    XCTAssertEqual(prefs.shortcut.active(.capture), key)
    prefs.quick = true
    prefs.history.policy.copies = true
    prefs.history.policy.excluded = "org.test.private"
    try prefs.history.clipboard.copy(.text("keep"))
    await prefs.history.flush()
    let second = Preferences(defaults: defaults, clipboard: Clipboard(TestBoard()), store: store)
    defer {
      second.shortcut.stop()
      second.history.stop()
    }
    second.registerShortcuts()
    XCTAssertTrue(second.quick)
    XCTAssertEqual(second.bindings[.capture], key)
    XCTAssertNil(second.shortcut.active(.capture))
    XCTAssertTrue(second.message?.contains("未生效") == true)
    prefs.shortcut.stop()
    second.update(key, for: .capture)
    XCTAssertEqual(second.shortcut.active(.capture), key)
    second.restoreShortcuts()
    XCTAssertTrue(second.quick)
    XCTAssertEqual(second.bindings.count, 2)
    XCTAssertEqual(second.bindings[.capture]?.label, "⇧⌘2")
    XCTAssertEqual(second.bindings[.history]?.label, "⇧⌘1")
    XCTAssertTrue(defaults.bool(forKey: "quickCopy"))
    XCTAssertNil(defaults.data(forKey: "captureKey"))
    XCTAssertEqual(second.history.policy, prefs.history.policy)
    let saved = try await store.list()
    XCTAssertEqual(saved.map(\.title), ["keep"])
  }
}

extension ShortcutTests {
  @MainActor func testDefaultHistoryAndCaptureRespectExplicitClear() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let prefs = Preferences(
      defaults: defaults, clipboard: Clipboard(TestBoard()), store: HistoryStore(url: nil))
    defer {
      prefs.shortcut.stop()
      prefs.history.stop()
    }
    XCTAssertEqual(prefs.bindings[.history]?.label, "⇧⌘1")
    XCTAssertEqual(prefs.bindings[.capture]?.label, "⇧⌘2")
    XCTAssertEqual(prefs.bindings.count, 2)
    XCTAssertFalse(prefs.history.policy.enabled)
    prefs.update(nil, for: .history)
    prefs.shortcut.stop()
    let next = Preferences(
      defaults: defaults, clipboard: Clipboard(TestBoard()), store: HistoryStore(url: nil))
    defer {
      next.shortcut.stop()
      next.history.stop()
    }
    XCTAssertNil(next.bindings[.history])
    XCTAssertEqual(next.bindings[.capture]?.label, "⇧⌘2")
    next.restoreShortcuts()
    XCTAssertEqual(next.bindings[.history]?.label, "⇧⌘1")
    XCTAssertEqual(next.bindings[.capture]?.label, "⇧⌘2")
    XCTAssertFalse(next.history.policy.enabled)
  }
}

extension ShortcutTests {
  @MainActor func testLegacyCustomBindingWinsOverNewHistoryShortcut() throws {
    let id = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let key = try XCTUnwrap(Command.history.defaultShortcut)
    defaults.set(try JSONEncoder().encode(key), forKey: "jsonKey")
    let settings = Preferences(
      defaults: defaults, clipboard: Clipboard(TestBoard()), store: HistoryStore(url: nil))
    defer {
      settings.shortcut.stop()
      settings.history.stop()
      defaults.removePersistentDomain(forName: id)
    }
    settings.registerShortcuts()
    XCTAssertEqual(settings.shortcut.active(.json), key)
    XCTAssertNil(settings.shortcut.active(.history))
    XCTAssertTrue(settings.message?.contains("历史快捷键未生效") == true)
    XCTAssertFalse(settings.history.policy.enabled)
    settings.restoreShortcuts()
    XCTAssertNil(settings.shortcut.active(.json))
    XCTAssertEqual(settings.shortcut.active(.history), key)
  }
}

extension ShortcutTests {
  @MainActor func testCustomHistoryKeySurvivesUpgradeWithoutTakingOverCapture() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = try Shortcut(
      code: UInt16(kVK_ANSI_7), flags: [.command, .control, .option, .shift], key: "7")
    let saved = try JSONEncoder().encode(key)
    defaults.set(saved, forKey: "historyKey")
    let prefs = Preferences(
      defaults: defaults, clipboard: Clipboard(TestBoard()), store: HistoryStore(url: nil))
    defer {
      prefs.history.stop()
      prefs.shortcut.stop()
    }
    prefs.registerShortcuts()
    XCTAssertEqual(prefs.shortcut.active(.history), key)
    XCTAssertEqual(prefs.shortcut.active(.capture)?.label, "⇧⌘2")
    prefs.update(try Command.capture.defaultShortcut, for: .history)
    XCTAssertNotNil(prefs.message)
    XCTAssertEqual(prefs.shortcut.active(.history), key)
    XCTAssertEqual(defaults.data(forKey: "historyKey"), saved)
    XCTAssertFalse(prefs.history.policy.enabled)
  }
}
