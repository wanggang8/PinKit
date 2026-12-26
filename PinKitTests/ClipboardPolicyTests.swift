import AppKit
import XCTest

@testable import PinKit

@MainActor final class TestBoard: ClipboardBacking {
  let name = NSPasteboard.Name.general
  var changeCount = 0
  var items: [NSPasteboardItem] = []
  var reads = 0
  var writes = 0
  var rejectWrites = false
  var beforeRead: (() -> Void)?
  var lastOptions: NSPasteboard.ContentsOptions?
  enum Permission { case allowed, denied, ask }
  var permission = Permission.allowed

  @available(macOS 15.4, *)
  var accessBehavior: NSPasteboard.AccessBehavior {
    switch permission {
    case .allowed: .alwaysAllow
    case .denied: .alwaysDeny
    case .ask: .ask
    }
  }
  var pasteboardItems: [NSPasteboardItem]? {
    let snapshot = items
    reads += 1
    beforeRead?()
    return snapshot
  }
  func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int {
    lastOptions = options
    items = []
    changeCount += 1
    return changeCount
  }
  func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
    writes += 1
    guard !rejectWrites, let values = objects as? [NSPasteboardItem] else { return false }
    items = values
    return true
  }
  func external(_ value: String) {
    let item = NSPasteboardItem()
    item.setString(value, forType: .string)
    items = [item]
    changeCount += 1
  }
  var text: String? { items.first?.string(forType: .string) }
}

@MainActor final class ClipboardPolicyTests: XCTestCase {
  private func withService(
    _ run: @MainActor (HistoryService, TestBoard, UserDefaults) async throws -> Void
  ) async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let board = TestBoard()
    let service = HistoryService(
      defaults: defaults, clipboard: Clipboard(board), store: HistoryStore(url: nil))
    defer {
      service.stop()
      defaults.removePersistentDomain(forName: suite)
    }
    try await run(service, board, defaults)
  }

  func testPolicyChangedDuringExternalReadDoesNotRecord() async throws {
    try await withService { service, board, _ in
      service.policy = HistoryPolicy(copies: true, external: true)
      board.external("must not be recorded")
      board.beforeRead = { [weak service] in service?.policy.external = false }
      service.checkForChange()
      await service.flush()
      let rows = try await service.store.list()
      XCTAssertTrue(rows.isEmpty)
      XCTAssertFalse(service.policy.observes)
      XCTAssertEqual(board.reads, 1)
    }
  }

  func testFlushKeepsRecopyOrderAfterCancellingQueuedWrites() async throws {
    try await withService { service, _, _ in
      service.policy.copies = true
      service.record(.text("cancelled first"))
      service.record(.text("cancelled last"))
      service.policy.paused = true
      service.policy.paused = false
      for text in ["first", "second", "third", "first"] {
        service.record(.text(text))
      }
      XCTAssertTrue(service.hasPendingWrites)
      service.stopObserving()
      await service.flush()
      XCTAssertFalse(service.hasPendingWrites)
      let rows = try await service.store.list()
      XCTAssertEqual(rows.map(\.title), ["first", "third", "second"])
    }
  }

  func testChangingDetectionSpeedPreservesQueuedAndUnreadCopies() async throws {
    try await withService { service, board, _ in
      service.policy = HistoryPolicy(copies: true, external: true)
      try service.clipboard.copy(.text("queued"))
      board.external("before speed change")
      service.policy.rapid = true
      service.checkForChange()
      board.external("during speed change")
      board.beforeRead = { [weak service] in service?.policy.rapid = false }
      service.checkForChange()
      board.beforeRead = nil
      await service.flush()
      let rows = try await service.store.list()
      XCTAssertEqual(rows.map(\.title), ["during speed change", "before speed change", "queued"])
      XCTAssertEqual(board.reads, 2)
    }
  }

  func testPauseReopenAndChangeDuringRead() async throws {
    try await withService { service, board, defaults in
      service.policy = HistoryPolicy(copies: true, external: true)
      board.external("stale")
      board.beforeRead = { [weak board] in board?.external("new") }
      service.checkForChange()
      board.beforeRead = nil
      XCTAssertEqual(service.issue, ClipboardError.changed.localizedDescription)
      service.checkForChange()
      await service.flush()
      XCTAssertNil(service.issue)
      let initial = try await service.store.list()
      let row = try XCTUnwrap(initial.first)
      try await service.store.star(row)
      try service.clipboard.copy(.text("new"))
      service.checkForChange()
      XCTAssertEqual(board.reads, 2)
      await service.flush()
      service.policy.paused = true
      service.stop()
      board.external("while paused")
      let restored = HistoryService(
        defaults: defaults, clipboard: Clipboard(board), store: service.store)
      defer { restored.stop() }
      XCTAssertTrue(restored.policy.paused)
      restored.checkForChange()
      restored.policy.paused = false
      restored.checkForChange()
      XCTAssertEqual(board.reads, 2)
      await restored.flush()
      let final = try await restored.store.list()
      XCTAssertEqual(final.map(\.title), ["new"])
      XCTAssertEqual(final.first?.id, row.id)
      XCTAssertEqual(final.first?.star, true)
    }
  }

  func testCategoryMatrixAndPermissionRevocation() async throws {
    guard #available(macOS 15.4, *) else { throw XCTSkip("Requires pasteboard access behavior") }
    try await withService { service, board, _ in
      for captures in [false, true] {
        for copies in [false, true] {
          await service.clear()
          service.policy = HistoryPolicy(captures: captures, copies: copies)
          try service.clipboard.copy(sampleClip())
          try service.clipboard.copy(.text("local"))
          try service.clipboard.copy(sampleClip(kind: .image, width: 601))
          service.checkForChange()
          await service.flush()
          let rows = try await service.store.list()
          XCTAssertEqual(rows.filter { $0.kind == .capture }.count, captures ? 1 : 0)
          XCTAssertEqual(rows.filter { $0.kind != .capture }.count, copies ? 2 : 0)
        }
      }
      let originals = try await service.store.list()
      service.policy = HistoryPolicy()
      try service.clipboard.copy(sampleClip())
      await service.flush()
      let kept = try await service.store.list()
      XCTAssertEqual(kept.map(\.updated), originals.map(\.updated))
      XCTAssertEqual(board.reads, 0)
      board.permission = .ask
      service.policy = HistoryPolicy(copies: true, external: true)
      XCTAssertTrue(service.restricted)
      board.external("unapproved")
      service.checkForChange()
      board.permission = .allowed
      service.configureObservation()
      board.external("permitted")
      service.checkForChange()
      await service.flush()
      board.permission = .denied
      board.external("blocked")
      service.checkForChange()
      XCTAssertTrue(service.restricted)
      do {
        try await PinBoard(clipboard: service.clipboard).paste()
        XCTFail("Expected paste to be denied")
      } catch {
        XCTAssertEqual(error as? ClipboardError, .restricted)
      }
      service.checkForChange()
      try service.clipboard.copy(.text("after denial"))
      await service.flush()
      let final = try await service.store.list()
      XCTAssertEqual(final.prefix(2).map(\.title), ["after denial", "permitted"])
      XCTAssertEqual(final.count, originals.count + 2)
      XCTAssertEqual(board.reads, 1)
      service.policy.copies = false
      service.policy.copies = true
      XCTAssertFalse(service.policy.external)
    }
  }
}

extension ClipboardPolicyTests {
  func testExternalReadCannotSurviveReenableOrExclusionChange() async throws {
    try await withService { service, board, _ in
      service.policy = HistoryPolicy(copies: true, external: true)
      board.external("excluded after start")
      board.beforeRead = { [weak service] in
        service?.policy.paused = true
        service?.policy.paused = false
      }
      service.checkForChange()
      board.external("source unknown")
      board.beforeRead = { [weak service] in service?.policy.excluded = "org.ignore" }
      service.checkForChange()
      board.beforeRead = nil
      service.policy.excluded = ""
      board.external("after reenable")
      service.checkForChange()
      await service.flush()
      let rows = try await service.store.list()
      XCTAssertEqual(rows.map(\.title), ["after reenable"])
    }
  }

  func testRejectedItemsDoNotLoadPromisedPayloads() async throws {
    final class Provider: NSObject, NSPasteboardItemDataProvider {
      var requests = 0
      func pasteboard(
        _ pasteboard: NSPasteboard?, item: NSPasteboardItem,
        provideDataForType type: NSPasteboard.PasteboardType
      ) {
        requests += 1
        item.setString("synthetic", forType: type)
      }
    }
    try await withService { service, board, _ in
      service.policy = HistoryPolicy(copies: true, external: true, excluded: "org.private")
      let provider = Provider()
      func item(_ source: String? = "org.test", marker: String? = nil) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if let source { item.setString(source, forType: .init("org.nspasteboard.source")) }
        if let marker { item.setData(Data(), forType: .init(marker)) }
        item.setDataProvider(provider, forTypes: [.string])
        return item
      }
      let capture = item(marker: "io.github.wanggang8.pinkit.capture")
      capture.setDataProvider(provider, forTypes: [.png])
      for items in [[item(nil)], [item("org.private")], [item(), item()], [capture]]
        + [
          "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
          "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword", "public.file-url",
        ].map({ [item(marker: $0)] })
      {
        board.items = items
        board.changeCount += 1
        service.checkForChange()
      }
      await service.flush()
      let rejected = try await service.store.list()
      XCTAssertTrue(rejected.isEmpty)
      XCTAssertNil(service.issue)
      XCTAssertEqual(provider.requests, 0)
      board.items = [item()]
      board.changeCount += 1
      service.checkForChange()
      await service.flush()
      let rows = try await service.store.list()
      XCTAssertEqual(provider.requests, 1)
      XCTAssertEqual(rows.map(\.title), ["synthetic"])
    }
  }
}

extension ClipboardPolicyTests {
  func testWakeSkipsContentCopiedWhileSleepingAndKeepsSingleObservation() async throws {
    try await withService { service, board, _ in
      service.policy = HistoryPolicy(copies: true, external: true)
      let center = NSWorkspace.shared.notificationCenter
      center.post(name: NSWorkspace.willSleepNotification, object: nil)
      board.external("sleep")
      service.checkForChange()
      XCTAssertEqual(board.reads, 0)
      center.post(name: NSWorkspace.didWakeNotification, object: nil)
      center.post(name: NSWorkspace.didWakeNotification, object: nil)
      service.checkForChange()
      XCTAssertEqual(board.reads, 0)
      board.external("after wake")
      service.checkForChange()
      service.checkForChange()
      await service.flush()
      let rows = try await service.store.list()
      XCTAssertEqual(rows.map(\.title), ["after wake"])
      XCTAssertEqual(board.reads, 1)
    }
  }
}

extension ClipboardPolicyTests {
  func testRapidObservationRequiresConsentAndDoesNotDropLegacySettings() throws {
    let legacy = Data(
      #"{"captures":true,"copies":true,"external":true,"paused":false,"excluded":"example"}"#.utf8)
    var policy = try JSONDecoder().decode(HistoryPolicy.self, from: legacy)
    XCTAssertTrue(policy.observes)
    XCTAssertNotEqual(policy.rapid, true)
    policy.rapid = true
    XCTAssertTrue(
      try JSONDecoder().decode(HistoryPolicy.self, from: JSONEncoder().encode(policy)).rapid == true
    )
    policy.paused = true
    XCTAssertFalse(policy.observes)
    policy.paused = false
    policy.copies = false
    XCTAssertFalse(policy.observes)
  }
}
