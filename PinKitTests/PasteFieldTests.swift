import AppKit
import XCTest

@testable import PinKit

@MainActor final class PasteFieldTests: XCTestCase {
  func testNativeTextInsertionReplacementAndProtectedFields() async throws {
    let w = NSWindow(
      contentRect: NSRect(x: 120, y: 100, width: 350, height: 160), styleMask: [.titled],
      backing: .buffered, defer: false)
    w.title = "PinKit · 输入框测试"
    w.isReleasedWhenClosed = false
    defer { w.close() }
    let input = NSSearchField(frame: NSRect(x: 20, y: 110, width: 300, height: 26))
    let password = NSSecureTextField(frame: NSRect(x: 20, y: 70, width: 300, height: 26))
    let readonly = NSTextField(frame: NSRect(x: 20, y: 30, width: 300, height: 26))
    readonly.isEditable = false
    readonly.isSelectable = true
    for field in [input, password, readonly] { w.contentView?.addSubview(field) }
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
    w.makeFirstResponder(input)
    try await Task.sleep(for: .milliseconds(120))
    let editor = try XCTUnwrap(w.firstResponder as? NSTextView)
    let pid = ProcessInfo.processInfo.processIdentifier
    editor.string = "a旧值b"
    editor.setSelectedRange(NSRange(location: 1, length: 2))
    let captured = await PasteTarget.read(pid: pid)
    let target = try XCTUnwrap(captured)
    XCTAssertEqual(target.selection, NSRange(location: 1, length: 2))
    var emptyOnly = target
    emptyOnly.write = .emptyChromeField
    XCTAssertNotEqual(emptyOnly, target)
    XCTAssertNotEqual(emptyOnly.insert("unsafe"), .success)
    XCTAssertEqual(editor.string, "a旧值b")
    let replace = target.insert("MBH")
    XCTAssertEqual(replace, .success)
    XCTAssertEqual(editor.string, "aMBHb")
    editor.setSelectedRange(NSRange(location: 4, length: 0))
    let caret = await PasteTarget.read(pid: pid)
    let insertion = try XCTUnwrap(caret)
    XCTAssertNotEqual(insertion, target)
    let inserted = insertion.insert("搜索")
    XCTAssertEqual(inserted, .success)
    XCTAssertEqual(editor.string, "aMBH搜索b")
    for blocked in [readonly, password] {
      XCTAssertTrue(w.makeFirstResponder(blocked))
      let invalid = await PasteTarget.read(pid: pid)
      XCTAssertNil(invalid)
    }
  }
}

extension PasteFieldTests {
  func testNativeTextAreaAllowsMissingEnabledButRejectsReadOnly() async throws {
    let w = NSWindow(
      contentRect: NSRect(x: 120, y: 100, width: 350, height: 160),
      styleMask: [.titled], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    defer { w.close() }
    let area = NSTextView(frame: w.contentView!.bounds)
    w.contentView = area
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
    XCTAssertTrue(w.makeFirstResponder(area))
    try await Task.sleep(for: .milliseconds(150))
    let pid = ProcessInfo.processInfo.processIdentifier
    area.string = "PinKit test"
    area.setSelectedRange(NSRange(location: 7, length: 4))
    let active = await PasteTarget.read(pid: pid)
    let selected = try XCTUnwrap(active)
    XCTAssertEqual(selected.insert("验证"), .success)
    XCTAssertEqual(area.string, "PinKit 验证")
    area.isEditable = false
    let disabled = await PasteTarget.read(pid: pid)
    XCTAssertNil(disabled)
    XCTAssertEqual(area.string, "PinKit 验证")
  }
}
