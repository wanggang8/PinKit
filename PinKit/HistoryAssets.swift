import CoreGraphics
import Foundation

// A new directory per write keeps the old pixels intact until SQLite commits.
struct HistoryAssets {
  let root: URL
  private let files = FileManager.default

  init(database: URL) {
    root = database.appendingPathExtension("images")
  }

  func write(_ clip: Clip, key: String) throws {
    let folder = try directory(key)
    try files.createDirectory(
      at: folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try clip.data.write(to: folder.appending(path: "original"))
    for size in [100, 620] {
      try Task.checkCancellation()
      try autoreleasepool {
        let preview = try clip.image(maxSize: size)
        try Renderer.encodePNG(preview).write(to: folder.appending(path: String(size)))
      }
    }
  }

  func read(_ key: String, size: Int? = nil) throws -> Data {
    let filename = size.map { $0 <= 100 ? "100" : ($0 <= 620 ? "620" : "original") } ?? "original"
    return try Data(contentsOf: directory(key).appending(path: filename), options: .mappedIfSafe)
  }

  func remove(_ keys: [String]) throws {
    for key in keys {
      do { try files.removeItem(at: directory(key)) } catch CocoaError.fileNoSuchFile { continue }
    }
  }

  func collect(except referenced: Set<String>) throws {
    guard files.fileExists(atPath: root.path) else { return }
    try remove(
      files.contentsOfDirectory(atPath: root.path).filter {
        UUID(uuidString: $0) != nil && !referenced.contains($0)
      })
  }

  private func directory(_ key: String) throws -> URL {
    guard UUID(uuidString: key) != nil else { throw HistoryError.version }
    return root.appending(path: key, directoryHint: .isDirectory)
  }
}
