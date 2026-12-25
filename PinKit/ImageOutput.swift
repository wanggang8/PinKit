import AppKit
import UniformTypeIdentifiers

@MainActor
enum ImageOutput {
  static func save(_ data: Data) async throws -> Bool {
    let panel = NSSavePanel()
    panel.level = .pinKitDialog
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue =
      tr("拾屏") + " " + Date.now.formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
      + ".png"
    guard panel.runModal() == .OK, let url = panel.url else { return false }
    try await write(data, to: url)
    return true
  }

  nonisolated static func write(_ data: Data, to url: URL) async throws {
    try await Task.detached(priority: .userInitiated) {
      try data.write(to: url, options: .atomic)
    }.value
  }
}

@MainActor
final class SaveCoordinator {
  private var count = 0
  private var failed = false
  private var waiters: [CheckedContinuation<Bool, Never>] = []
  var isSaving: Bool { count > 0 }

  func perform(_ save: () async throws -> Bool) async throws -> Bool {
    if count == 0 { failed = false }
    count += 1
    defer {
      count -= 1
      if count == 0 {
        for waiter in waiters { waiter.resume(returning: !failed) }
        waiters.removeAll()
      }
    }
    do { return try await save() } catch {
      failed = true
      throw error
    }
  }

  func waitForSaves() async -> Bool {
    guard isSaving else { return true }
    return await withCheckedContinuation { waiters.append($0) }
  }
}
