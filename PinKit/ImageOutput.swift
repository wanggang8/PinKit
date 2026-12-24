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
