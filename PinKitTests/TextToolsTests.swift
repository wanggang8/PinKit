import AppKit
import Carbon.HIToolbox
import XCTest

@testable import PinKit

@MainActor final class TextToolsTests: XCTestCase {
  func testCompactionChangesOnlyWhitespaceOutsideTokens() throws {
    let compact = #"""
      {"a":-0.010E+9999,"a":123456789012345678901234567890,"s":"\uD83D\uDC08 \\ \" \/ é","x":[{},[],null,true,false]}
      """#
    let formatted = try JSONFormatter.format(compact)
    XCTAssertEqual(
      Array(try JSONFormatter.format(formatted, compact: true).utf8), Array(compact.utf8))
    XCTAssertEqual(try JSONFormatter.format(" \n 1e9999\t", compact: true), "1e9999")
  }

  func testNestingLimitIncludesEmptyContainers() throws {
    func nested(_ count: Int, around value: String) -> String {
      String(repeating: "[", count: count) + value + String(repeating: "]", count: count)
    }
    for value in ["[]", "{}", "[0]"] {
      let valid = nested(511, around: value)
      XCTAssertEqual(try JSONFormatter.format(valid, compact: true), valid)
      for compact in [false, true] {
        XCTAssertThrowsError(try JSONFormatter.format(nested(512, around: value), compact: compact))
        {
          XCTAssertEqual(($0 as? JSONIssue)?.range.location, 512)
        }
      }
    }
  }

  func testMalformedTokensNeverBecomeValidThroughCompaction() {
    for invalid in [
      "[1,]", "[,2]", "[1 2]", "[1,,2]", "[}", "01", "1e+", "-.1", "1.", "n ull", "truefalse",
      #"{"a" 1}"#, #"{"a":1,}"#, #"{a:1}"#, #"{"a":1]"#, "[] true", "\"\n\"",
      #""\x00""#, #""\u123""#, #""\uDC00""#, #""\uD800""#, #""\uD800\u1234""#,
    ] {
      XCTAssertThrowsError(try JSONFormatter.format(invalid, compact: true), invalid) {
        XCTAssertTrue($0 is JSONIssue, invalid)
      }
    }
  }

  func testEditedDraftSurvivesNewResultsAndKeepsSourcePolicy() async throws {
    let board = TestBoard()
    let tools = TextTools(Clipboard(board))
    var recorded: [Clip] = []
    tools.clipboard.onCopy = { recorded.append($0) }
    tools.json = "[1]"
    let original = "  识字\r\n  结果   A\t  B \nnext\nline "
    tools.receiveOCR(original, canRecord: false)
    XCTAssertEqual(tools.content, "[1]")
    tools.editingJSON = false
    tools.cleanSpaces()
    XCTAssertEqual(tools.content, "识字\r\n结果 A B\nnext\nline")
    tools.mergeLines()
    XCTAssertEqual(tools.content, "识字结果 A B next line")
    tools.content += " 校对"
    tools.receiveOCR("未编辑", canRecord: true)
    tools.receiveOCR("新结果", canRecord: true)
    XCTAssertEqual(tools.draftCount, 2)
    XCTAssertEqual(tools.result, "新结果")
    let copied = await tools.apply(format: false, copy: true)
    XCTAssertTrue(copied)
    XCTAssertEqual(recorded.compactMap(\.text), ["新结果"])
    tools.selectedDraft = 1
    XCTAssertEqual(tools.content, "识字结果 A B next line 校对")
    let restricted = await tools.apply(format: false, copy: true)
    XCTAssertTrue(restricted)
    XCTAssertEqual(board.text, tools.content)
    XCTAssertFalse(Clipboard.allowed(try XCTUnwrap(board.items.first), excluding: []))
    XCTAssertEqual(recorded.count, 1)
    tools.restoreOriginal()
    XCTAssertEqual(tools.result, original)
    XCTAssertFalse(tools.canRecord)
    tools.content = ""
    XCTAssertTrue(tools.hasOCR)
    tools.restoreOriginal()
    XCTAssertEqual(tools.content, original)
    tools.editingJSON = true
    XCTAssertEqual(tools.content, "[1]")
    XCTAssertTrue(tools.canRecord)
  }

  func testCancelLeavesLargeDraftAndClipboardAlone() async {
    let board = TestBoard()
    board.external("untouched")
    let tools = TextTools(Clipboard(board))
    let input = "[" + String(repeating: " 1,", count: 50000) + "2]"
    for compact in [false, true] {
      tools.json = input
      let job = Task { await tools.apply(format: true, copy: true, compact: compact) }
      for _ in 0..<1000 where !tools.formatting { await Task.yield() }
      XCTAssertTrue(tools.formatting)
      tools.cancelFormatting()
      let applied = await job.value
      XCTAssertFalse(applied)
      XCTAssertFalse(tools.formatting)
      XCTAssertNil(tools.message)
      XCTAssertEqual(tools.json, input)
      XCTAssertEqual(board.text, "untouched")
      XCTAssertEqual(board.writes, 0)
    }
  }

  func testErrorPositionAndEditorHighlightWithCRLFAndEmoji() async throws {
    let board = TestBoard()
    let tools = TextTools(Clipboard(board))
    tools.json = "{\r\n  \"🐈\": [1,]\r\n}"
    let panel = TextToolPanel(tools: tools)
    defer { panel.close() }
    panel.setContentSize(.init(width: 522, height: 282))
    panel.makeKeyAndOrderFront(nil)
    let applied = await tools.apply(format: true, copy: true, compact: true)
    XCTAssertFalse(applied)
    let issue = try XCTUnwrap(tools.failure as? JSONIssue)
    XCTAssertEqual(issue.line, 2)
    XCTAssertEqual(issue.column, 11)
    XCTAssertEqual((tools.json as NSString).substring(with: issue.range), "]")
    try await Task.sleep(for: .milliseconds(100))
    let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
    XCTAssertEqual(editor.selectedRange(), issue.range)
    let language = LanguageSettings.shared
    defer { language.apply(.system, preferred: ["zh"]) }
    editor.setSelectedRange(NSRange(location: 1, length: 2))
    language.apply(.english)
    panel.appearance = NSAppearance(named: .darkAqua)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertTrue(panel.firstResponder === editor)
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 1, length: 2))
    XCTAssertEqual(board.writes, 0)
    editor.insertText("2]", replacementRange: issue.range)
    XCTAssertNil(tools.message)
    let fixed = await tools.apply(format: true, copy: true, compact: true)
    XCTAssertTrue(fixed)
    XCTAssertEqual(board.text, #"{"🐈":[1,2]}"#)
  }

  func testOpeningDraftDoesNotReadClipboardAndPublicPasteStaysRecordable() async throws {
    let board = TestBoard()
    let tools = TextTools(Clipboard(board))
    let panel = TextToolPanel(tools: tools)
    defer { panel.close() }
    panel.makeKeyAndOrderFront(nil)
    try await Task.sleep(for: .milliseconds(100))
    let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
    XCTAssertEqual(board.reads, 0)

    let source = NSPasteboard.withUniqueName()
    defer { source.releaseGlobally() }
    try Clipboard(source).copy(.text("[1]"))
    XCTAssertTrue(editor.readSelection(from: source, type: .string))
    XCTAssertEqual(tools.content, "[1]")
    XCTAssertTrue(tools.canRecord)
    XCTAssertEqual(board.reads, 0)
  }

  func testPrivatePasteRestrictsOnlyTheReceivingDraftThroughUndoAndCopy() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let tools = TextTools(Clipboard(board))
    tools.clipboard.onCopy = { _ in XCTFail("Private text entered history") }
    tools.editingJSON = false
    tools.receiveOCR("[42]", canRecord: false)
    try tools.copyText(tools.content)
    tools.receiveOCR("public", canRecord: true)

    for json in [true, false] {
      tools.editingJSON = json
      XCTAssertTrue(tools.canRecord)
      let panel = TextToolPanel(tools: tools)
      defer { panel.close() }
      panel.makeKeyAndOrderFront(nil)
      try await Task.sleep(for: .milliseconds(100))
      let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
      editor.selectAll(nil)
      let pasted = try XCTUnwrap(board.string(forType: .string))
      let beforePaste = tools.content
      XCTAssertTrue(editor.readSelection(from: board))
      XCTAssertEqual(tools.content, pasted)
      XCTAssertFalse(tools.canRecord)
      editor.undoManager?.undo()
      XCTAssertEqual(tools.content, beforePaste)
      XCTAssertFalse(tools.canRecord)
      editor.undoManager?.redo()
      XCTAssertEqual(tools.content, pasted)
      guard !tools.canRecord else { return XCTFail("Redo lost the recording restriction") }
      editor.selectAll(nil)
      let change = board.changeCount
      let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
      XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(copy.action), to: editor, from: copy))
      XCTAssertNotEqual(board.changeCount, change)
      XCTAssertFalse(Clipboard.allowed(try XCTUnwrap(board.pasteboardItems?.first), excluding: []))
      let copied = await tools.apply(format: json, copy: true)
      XCTAssertTrue(copied)
      XCTAssertFalse(Clipboard.allowed(try XCTUnwrap(board.pasteboardItems?.first), excluding: []))
    }
    tools.receiveOCR("new", canRecord: true)
    XCTAssertTrue(tools.canRecord)
    XCTAssertEqual(tools.draftCount, 2)
    tools.selectedDraft = 1
    XCTAssertFalse(tools.canRecord)
    tools.editingJSON = true
    XCTAssertFalse(tools.canRecord)
  }

  func testPrivateSelectionCopyAndCutUseConcealedType() async throws {
    let board = TestBoard()
    let tools = TextTools(Clipboard(board))
    tools.editingJSON = false
    tools.receiveOCR("private", canRecord: false)
    let panel = TextToolPanel(tools: tools)
    defer { panel.close() }
    panel.makeKeyAndOrderFront(nil)
    try await Task.sleep(for: .milliseconds(100))
    let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
    editor.setSelectedRange(NSRange(location: 0, length: 3))
    editor.copy(nil)
    XCTAssertEqual(board.text, "pri")
    XCTAssertFalse(Clipboard.allowed(try XCTUnwrap(board.items.first), excluding: []))
    board.rejectWrites = true
    editor.cut(nil)
    XCTAssertEqual(tools.content, "private")
    board.rejectWrites = false
    editor.cut(nil)
    XCTAssertEqual(tools.content, "vate")
    XCTAssertFalse(Clipboard.allowed(try XCTUnwrap(board.items.first), excluding: []))
    tools.receiveOCR("public", canRecord: true)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(editor.string, "public")
    XCTAssertFalse(editor.undoManager?.canUndo == true)
    tools.selectedDraft = 1
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(editor.string, "vate")
    tools.restoreOriginal()
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(editor.string, "private")
    XCTAssertTrue(editor.undoManager?.canUndo == true)
    editor.undoManager?.undo()
    XCTAssertEqual(editor.string, "vate")
    XCTAssertEqual(tools.content, "vate")
    XCTAssertFalse(tools.canRecord)
    let copied = await tools.apply(format: false, copy: true)
    XCTAssertTrue(copied)
    XCTAssertEqual(board.text, "vate")
    XCTAssertFalse(Clipboard.allowed(try XCTUnwrap(board.items.first), excluding: []))
  }
}

extension TextToolsTests {
  func testCompactEditorsKeepSelectionAcrossLanguageAndAppearanceChanges() async throws {
    let language = LanguageSettings.shared
    defer { language.apply(.system, preferred: ["zh"]) }
    let tools = TextTools(Clipboard(TestBoard()))
    tools.json = "{\n  \"value\": 1,\n}"
    tools.editingJSON = false
    tools.receiveOCR("First draft", canRecord: false)
    tools.content += " edited"
    tools.receiveOCR("拾屏\nPinKit", canRecord: true)
    for json in [false, true] {
      tools.editingJSON = json
      let panel = TextToolPanel(tools: tools)
      defer { panel.close() }
      panel.setContentSize(.init(width: 522, height: 282))
      panel.makeKeyAndOrderFront(nil)
      if json { _ = await tools.apply(format: true, copy: false) }
      for english in [false, true] {
        language.apply(english ? .english : .chinese)
        panel.appearance = NSAppearance(named: english ? .darkAqua : .aqua)
        try await Task.sleep(for: .milliseconds(100))
        let view = try XCTUnwrap(panel.contentView)
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        XCTAssertEqual(editor.string, tools.content)
        XCTAssertEqual(view.bounds.width, 522)
        let viewport = try XCTUnwrap(editor.enclosingScrollView)
        XCTAssertTrue(view.bounds.contains(viewport.convert(viewport.bounds, to: view)))
        if let issue = tools.failure as? JSONIssue {
          XCTAssertEqual(editor.selectedRange(), issue.range)
        }
      }
    }
  }
}

extension TextToolsTests {
  func testCopyAndReturnWaitsForSuccessAndEscOnlyReturns() throws {
    let board = TestBoard()
    let tools = TextTools(Clipboard(board))
    tools.json = #"{"count": 40}"#
    func press(_ code: Int, in panel: TextToolPanel) throws {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero,
          modifierFlags: code == kVK_Escape ? [] : [.command], timestamp: 0,
          windowNumber: panel.windowNumber, context: nil, characters: "",
          charactersIgnoringModifiers: "",
          isARepeat: false, keyCode: UInt16(code)))
      XCTAssertTrue(panel.performKeyEquivalent(with: event))
    }
    var returns = [Bool]()
    let panel = TextToolPanel(tools: tools)
    defer { panel.close() }
    panel.onReturn = { returns.append($0) }
    panel.makeKeyAndOrderFront(nil)
    board.rejectWrites = true
    try press(kVK_Return, in: panel)
    XCTAssertTrue(returns.isEmpty)
    XCTAssertTrue(panel.isVisible)
    board.rejectWrites = false
    try press(kVK_Return, in: panel)
    XCTAssertEqual(returns, [true])
    XCTAssertEqual(board.text, tools.json)
    XCTAssertFalse(panel.isVisible)
    let originalWrites = board.writes
    let review = TextToolPanel(tools: tools, origin: .history)
    defer { review.close() }
    review.onReturn = { returns.append($0) }
    review.makeKeyAndOrderFront(nil)
    try press(kVK_Escape, in: review)
    XCTAssertEqual(returns, [true, false])
    XCTAssertEqual(board.writes, originalWrites)
  }
}
