import AppKit
import ImageIO
import XCTest

@testable import PinKit

@MainActor final class PrivacyRegressionTests: XCTestCase {
  func testCaptureClassificationSurvivesClipboardRecreation() async throws {
    let pb = NSPasteboard.withUniqueName()
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let store = HistoryStore(url: nil)
    let first = HistoryService(defaults: defaults, clipboard: Clipboard(pb), store: store)
    first.policy.copies = true
    let shot = try sampleClip()
    try first.clipboard.copy(shot)
    await first.flush()
    first.stop()
    let next = HistoryService(defaults: defaults, clipboard: Clipboard(pb), store: store)
    defer {
      next.stop()
      defaults.removePersistentDomain(forName: suite)
      pb.releaseGlobally()
    }
    let restored = try await next.clipboard.readForPin()
    XCTAssertEqual(restored.kind, .capture)
    try next.clipboard.copy(restored)
    await next.flush()
    let rows = try await store.list()
    XCTAssertTrue(rows.isEmpty)
  }

  func testPromotionReplacesImportedMetadataAndKeepsStar() async throws {
    let shot = try sampleClip()
    let data = NSMutableData()
    let dest = try XCTUnwrap(
      CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    let marker = "OLD_COMMENT"
    CGImageDestinationAddImage(
      dest, try shot.image(),
      [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: marker]] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    XCTAssertNotNil((data as Data).range(of: Data(marker.utf8)))
    let store = HistoryStore(url: nil)
    try await store.record(Clip(kind: .image, data: data as Data))
    let prior = try await store.list()
    let old = try XCTUnwrap(prior.first)
    try await store.star(old)
    try await store.record(shot)
    let rows = try await store.list()
    XCTAssertEqual(rows.map(\.id), [old.id])
    XCTAssertTrue(rows[0].star)
    XCTAssertEqual(rows[0].kind, .capture)
    let current = try await store.clip(old.id)
    XCTAssertEqual(current.data, shot.data)
  }

  func testSearchZeroAndInvisibleSelection() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let board = TestBoard()
    let history = HistoryService(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    let model = HistoryModel(history: history, pins: PinBoard(clipboard: history.clipboard))
    defer {
      model.close()
      history.stop()
      defaults.removePersistentDomain(forName: suite)
      LanguageSettings.shared.apply(.system, preferred: ["zh"])
    }
    try await history.store.record(.text("sample"))
    try await history.store.record(.text("012"))
    try await history.store.record(try sampleClip())
    await model.load()
    model.query = "0"
    XCTAssertEqual(model.results.filter { $0.kind == .text }.map(\.title), ["012"])
    LanguageSettings.shared.apply(.english)
    model.query = "Screenshot ·"
    let selected = try XCTUnwrap(model.current)
    LanguageSettings.shared.apply(.chinese)
    XCTAssertTrue(model.results.isEmpty)
    XCTAssertNil(model.current)
    await model.act(.copy, on: selected)
    XCTAssertEqual(board.writes, 0)
  }
}

extension PrivacyRegressionTests {
  func testTIFFChangesDuringConversionCannotEnterHistory() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let board = TestBoard()
    let history = HistoryService(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    defer {
      history.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    history.policy = HistoryPolicy(copies: true, external: true)
    let tiff = try XCTUnwrap(
      NSBitmapImageRep(cgImage: testFrame().image).representation(using: .tiff, properties: [:]))
    func start() {
      let item = NSPasteboardItem()
      item.setData(tiff, forType: .tiff)
      board.items = [item]
      board.changeCount += 1
      history.checkForChange()
    }
    start()
    board.external("replaced")
    await history.flush()
    let replaced = try await history.store.list()
    XCTAssertTrue(replaced.isEmpty)
    start()
    history.policy.paused = true
    await history.flush()
    let paused = try await history.store.list()
    XCTAssertTrue(paused.isEmpty)
    history.policy.paused = false
    start()
    await history.flush()
    let accepted = try await history.store.list()
    XCTAssertEqual(accepted.map(\.kind), [.image])
    let png = try await history.store.clip(XCTUnwrap(accepted.first?.id))
    XCTAssertEqual(try png.image().width, 640)
  }

  func testInflightFormatDoesNotReplaceDraftOrClipboard() async throws {
    let board = TestBoard()
    let tools = TextTools(Clipboard(board))
    let input = "[" + String(repeating: "12345,", count: 50000) + "0]"
    tools.content = input
    let first = Task { await tools.apply(format: true, copy: true) }
    for _ in 0..<1000 where !tools.formatting { await Task.yield() }
    XCTAssertTrue(tools.formatting)
    tools.content = "newer draft"
    let changed = await first.value
    XCTAssertFalse(changed)
    XCTAssertEqual(tools.json, "newer draft")
    XCTAssertEqual(board.writes, 0)
    tools.content = input
    let second = Task { await tools.apply(format: true, copy: true) }
    for _ in 0..<1000 where !tools.formatting { await Task.yield() }
    XCTAssertTrue(tools.formatting)
    board.external("newer copy")
    let copied = await second.value
    XCTAssertFalse(copied)
    XCTAssertEqual(board.text, "newer copy")
    XCTAssertNotNil(tools.message)
  }

  func testSaveWaitsForAllWritesAndReportsFailure() async throws {
    let coordinator = SaveCoordinator()
    var resume: CheckedContinuation<Bool, Never>?
    let slow = Task {
      try await coordinator.perform { await withCheckedContinuation { resume = $0 } }
    }
    while resume == nil { await Task.yield() }
    let quit = Task { await coordinator.waitForSaves() }
    await Task.yield()
    XCTAssertTrue(coordinator.isSaving)
    do {
      _ = try await coordinator.perform { throw CocoaError(.fileWriteOutOfSpace) }
      XCTFail("Expected write error")
    } catch {}
    XCTAssertTrue(coordinator.isSaving)
    resume?.resume(returning: true)
    _ = try await slow.value
    let permitted = await quit.value
    XCTAssertFalse(permitted)
    XCTAssertFalse(coordinator.isSaving)
    let next = await coordinator.waitForSaves()
    XCTAssertTrue(next)
  }
}

extension PrivacyRegressionTests {
  func testCaptureMarkerNeverOverridesSensitiveFlag() async throws {
    let board = TestBoard()
    var shot = try sampleClip()
    shot.canRecord = false
    try Clipboard(board).copy(shot)
    let reader = Clipboard(board)
    XCTAssertNil(try reader.snapshot(manualPin: false))
    let pin = try await reader.readForPin()
    XCTAssertEqual(pin.kind, .capture)
    XCTAssertFalse(pin.canRecord)
  }

  func testEvictionDoesNotCopyOrSelectANeighbor() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let store = HistoryStore(url: nil, maxCount: 2)
    let board = TestBoard()
    let history = HistoryService(defaults: defaults, clipboard: Clipboard(board), store: store)
    let model = HistoryModel(history: history, pins: PinBoard(clipboard: history.clipboard))
    defer {
      model.close()
      history.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    try await store.record(.text("older"))
    try await store.record(.text("neighbor"))
    await model.load()
    let row = try XCTUnwrap(model.rows.last)
    model.selected = row.id
    try await store.record(.text("new"))
    await model.act(.copy, on: row)
    XCTAssertNil(model.current)
    XCTAssertEqual(model.results.map(\.title), ["neighbor"])
    XCTAssertEqual(board.writes, 0)
    XCTAssertEqual(model.error, HistoryError.missing.localizedDescription)
  }
}
