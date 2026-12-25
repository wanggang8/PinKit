import AppKit
import XCTest

@testable import PinKit

@MainActor final class LanguageTests: XCTestCase {
  func testPreferenceOrderAndFallback() {
    XCTAssertEqual(AppLanguage.system.resolved(preferred: ["zh-Hans-CN", "en"]), .chinese)
    XCTAssertEqual(AppLanguage.system.resolved(preferred: ["fr", "en-GB", "zh"]), .english)
    XCTAssertEqual(AppLanguage.system.resolved(preferred: ["it", "zh-Hant"]), .chinese)
    XCTAssertEqual(AppLanguage.system.resolved(preferred: ["fr"]), .english)
    XCTAssertEqual(AppLanguage.chinese.resolved(preferred: ["en"]), .chinese)
    XCTAssertEqual(AppLanguage.english.resolved(preferred: ["zh"]), .english)
  }

  func testStoredChoiceAndExistingKeyboardBindings() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let language = LanguageSettings.shared
    defer {
      defaults.removePersistentDomain(forName: suite)
      language.apply(.system, preferred: ["zh"])
    }
    let shortcut = try Shortcut(code: 49, flags: [.control, .option], key: " ")
    let data = try JSONEncoder().encode(shortcut)
    language.select(.english, in: defaults)
    language.apply(.chinese)
    XCTAssertEqual(shortcut.label, "⌃⌥空格")
    language.load(from: defaults)
    XCTAssertEqual(language.selection, .english)
    XCTAssertEqual(Command.capture.name, "Capture Area")
    XCTAssertEqual(try JSONDecoder().decode(Shortcut.self, from: data).label, "⌃⌥Space")
    XCTAssertEqual(
      HistoryError.database(42).localizedDescription, "History database error (SQLite 42).")
    XCTAssertEqual(
      ShortcutError.system(-123).localizedDescription, "Couldn’t update the shortcut (error -123).")
    XCTAssertEqual(tr("%@ 已复制", "#EA4500"), "Copied #EA4500")
    language.apply(.system, preferred: ["zh"])
    XCTAssertEqual(Command.capture.name, "区域截图")
    language.apply(.system, preferred: ["en"])
    XCTAssertEqual(Command.capture.name, "Capture Area")
  }

  func testSwitchPreservesHistoryAndDrafts() async throws {
    let language = LanguageSettings.shared
    defer { language.apply(.system, preferred: ["zh"]) }
    let store = HistoryStore(url: nil)
    try await store.record(.text("截图"))
    try await store.record(try sampleClip())
    let rows = try await store.list()
    let row = try XCTUnwrap(rows.first { $0.kind == .capture })
    let text = try XCTUnwrap(rows.first { $0.kind == .text })
    let tools = TextTools(Clipboard(TestBoard()))
    tools.json = "{bad"
    tools.result = "识字结果"
    let applied1 = await tools.apply(format: true, copy: false)
    XCTAssertFalse(applied1)
    language.apply(.english)
    XCTAssertTrue(row.title.hasPrefix("Screenshot · "))
    XCTAssertEqual(text.title, "截图")
    XCTAssertEqual(tools.json, "{bad")
    XCTAssertEqual(tools.result, "识字结果")
    XCTAssertTrue(tools.message?.hasPrefix("Invalid JSON") == true)
    language.apply(.chinese)
    XCTAssertTrue(row.title.hasPrefix("截图 · "))
    XCTAssertTrue(tools.message?.hasPrefix("JSON 无效") == true)
  }
}
