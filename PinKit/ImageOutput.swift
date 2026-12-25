import AppKit
import UniformTypeIdentifiers

@MainActor
enum ImageOutput {
  static func chooseDirectory(current: URL?) -> URL? {
    let panel = NSOpenPanel()
    panel.level = .pinKitDialog
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.directoryURL = current
    panel.prompt = tr("选择文件夹")
    return panel.runModal() == .OK ? panel.url : nil
  }

  static func quickSave(_ data: Data, to folder: URL, date: Date = .now) async throws -> URL {
    let name = tr("拾屏") + " " + date.formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
    return try await Task.detached(priority: .userInitiated) {
      var number = 1
      while true {
        try Task.checkCancellation()
        let stem = number == 1 ? name : name + " " + String(number)
        let file = folder.appendingPathComponent(stem).appendingPathExtension("png")
        do {
          try data.write(to: file, options: .withoutOverwriting)
          return file
        } catch CocoaError.fileWriteFileExists { number += 1 }
      }
    }.value
  }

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
