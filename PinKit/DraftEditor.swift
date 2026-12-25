import AppKit
import SwiftUI

struct DraftEditor: NSViewRepresentable {
  @ObservedObject var tools: TextTools

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    let editor = DraftTextView(frame: scroll.contentView.bounds)
    editor.isRichText = false
    editor.font =
      tools.editingJSON
      ? .monospacedSystemFont(ofSize: 14, weight: .regular) : .systemFont(ofSize: 14)
    editor.drawsBackground = false
    editor.allowsUndo = true
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.enabledTextCheckingTypes = 0
    editor.isVerticallyResizable = true
    editor.autoresizingMask = [.width]
    editor.textContainer?.widthTracksTextView = true
    editor.tools = tools
    for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
      NotificationCenter.default.addObserver(
        editor, selector: #selector(DraftTextView.syncDraft), name: name, object: editor.undoManager
      )
    }
    scroll.documentView = editor
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    (scroll.documentView as? DraftTextView)?.refresh()
  }
}

private final class DraftTextView: NSTextView {
  weak var tools: TextTools?
  private var draftID: UUID?
  private var highlighted: NSRange?
  private let edits = UndoManager()
  override var undoManager: UndoManager? { edits }
  private var updating = false

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    window?.initialFirstResponder = self
  }

  override func didChangeText() {
    super.didChangeText()
    syncDraft()
  }

  @objc func syncDraft() {
    guard !updating, let tools, draftID == tools.draftID else { return }
    if !string.utf8.elementsEqual(tools.content.utf8) { tools.content = string }
  }

  private func switchDraft(to tools: TextTools) {
    draftID = tools.draftID
    string = tools.content
    edits.removeAllActions()
    setSelectedRange(NSRange(location: 0, length: 0))
  }

  func refresh() {
    guard let tools else { return }
    if draftID != tools.draftID {
      switchDraft(to: tools)
    } else if !string.utf8.elementsEqual(tools.content.utf8) {
      updating = true
      insertText(tools.content, replacementRange: NSRange(location: 0, length: string.utf16.count))
      updating = false
      setSelectedRange(NSRange(location: 0, length: 0))
    }
    let range = (tools.failure as? JSONIssue)?.range
    if let range, range != highlighted {
      setSelectedRange(range)
      scrollRangeToVisible(range)
    }
    highlighted = range
  }

  override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
    guard let tools, draftID == tools.draftID else { return false }
    let change = board.changeCount
    let clipboard = tools.clipboard
    let own = board.name == clipboard.board.name && change == clipboard.ownChange
    let allowed = board.pasteboardItems?.allSatisfy {
      Clipboard.allowed($0, excluding: own ? [] : clipboard.exclusions)
    }
    guard super.readSelection(from: board, type: type) else { return false }
    if allowed != true || board.changeCount != change { tools.restrictRecording() }
    return true
  }

  override func copy(_ sender: Any?) {
    guard let tools, draftID == tools.draftID else { return }
    if tools.canRecord { return super.copy(sender) }
    copySelection(to: tools)
  }

  override func cut(_ sender: Any?) {
    guard let tools, draftID == tools.draftID else { return }
    if tools.canRecord { return super.cut(sender) }
    if copySelection(to: tools) { delete(sender) }
  }

  @discardableResult private func copySelection(to tools: TextTools) -> Bool {
    let range = selectedRange()
    guard range.length > 0 else { return false }
    do {
      try tools.copyText((string as NSString).substring(with: range))
      return true
    } catch {
      tools.failure = error
      return false
    }
  }
}
