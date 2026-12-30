import CoreGraphics
import Foundation
import ImageIO

// A new directory per write keeps the old pixels intact until SQLite commits.
struct HistoryAssets {
  private static let sizes = [100, 620]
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
    for size in Self.sizes { try makePreview(clip, size: size, folder: folder, repair: false) }
  }

  @discardableResult private func makePreview(_ clip: Clip, size: Int, folder: URL, repair: Bool)
    throws
    -> (image: CGImage, cached: Bool)
  {
    try Task.checkCancellation()
    return try autoreleasepool {
      let preview = try clip.image(maxSize: size)
      let bytes = try Renderer.encodePNG(preview)
      try Task.checkCancellation()
      do {
        try bytes.write(to: folder.appending(path: String(size)), options: .atomic)
        return (preview, true)
      } catch let error as CocoaError where repair {
        NSLog(
          "PinKit: thumbnail repair failed for %@ (%d px, Cocoa %d)", folder.lastPathComponent,
          size, error.errorCode)
        return (preview, false)
      }
    }
  }

  private func fileSize(_ file: URL) throws -> Int? {
    do {
      let attrs = try files.attributesOfItem(atPath: file.path)
      guard attrs[.type] as? FileAttributeType == .typeRegular else { return nil }
      return (attrs[.size] as? NSNumber)?.intValue
    } catch CocoaError.fileReadNoSuchFile { return nil }
  }

  private func checkedFolder(_ key: String) throws -> URL {
    guard UUID(uuidString: key) != nil else { throw HistoryError.unavailable }
    let folder = try directory(key)
    do {
      let attrs = try files.attributesOfItem(atPath: folder.path)
      guard attrs[.type] as? FileAttributeType == .typeDirectory else {
        throw HistoryError.unavailable
      }
      return folder
    } catch CocoaError.fileReadNoSuchFile { throw HistoryError.unavailable }
  }

  func hasOriginal(_ key: String, bytes: Int) -> Bool {
    guard let folder = try? checkedFolder(key) else { return false }
    let url = folder.appending(path: "original")
    guard bytes > 0, (try? fileSize(url)) == bytes else { return false }
    return validHeader(url)
  }

  private func validHeader(_ url: URL) -> Bool {
    guard
      let source = CGImageSourceCreateWithURL(
        url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      CGImageSourceGetCount(source) > 0
    else { return false }
    return CGImageSourceGetStatus(source) == .statusComplete
  }

  func original(_ key: String, bytes: Int) throws -> Data {
    let url = try checkedFolder(key).appending(path: "original")
    guard bytes > 0, try fileSize(url) == bytes else { throw HistoryError.unavailable }
    let data: Data
    do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch CocoaError
      .fileReadNoSuchFile
    { throw HistoryError.unavailable }
    guard data.count == bytes, let source = try? Clip.source(data),
      CGImageSourceGetStatus(source.image) == .statusComplete
    else { throw HistoryError.unavailable }
    return data
  }

  private func cachedPreview(_ folder: URL, stored: Int, size: Int) throws -> CGImage? {
    let url = folder.appending(path: String(stored))
    guard let count = try fileSize(url), count > 0 else { return nil }
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    return try? Clip(kind: .image, data: data).image(maxSize: size)
  }

  func preview(_ key: String, bytes: Int, size: Int) throws -> (image: CGImage, repaired: Bool) {
    let folder = try checkedFolder(key)
    guard let stored = Self.sizes.first(where: { $0 >= size }) else {
      return (try Clip(kind: .image, data: original(key, bytes: bytes)).image(maxSize: size), false)
    }
    if let image = try cachedPreview(folder, stored: stored, size: size) { return (image, false) }
    let clip = try Clip(kind: .image, data: original(key, bytes: bytes))
    let result = try makePreview(clip, size: stored, folder: folder, repair: true)
    return (size == stored ? result.image : try clip.image(maxSize: size), result.cached)
  }

  func upgrade(_ key: String, bytes: Int) throws -> Int {
    do {
      try autoreleasepool { try repairMissingPreviews(key, bytes: bytes) }
    } catch is CancellationError { throw CancellationError() } catch {
      NSLog(
        "PinKit: image unavailable during upgrade %@ (%@ %d)", key, (error as NSError).domain,
        (error as NSError).code)
    }
    do { return try diskBytes(key) } catch let error as CocoaError {
      // A file-level error must not prevent rebuilding unrelated database records.
      NSLog(
        "PinKit: cannot measure image %@, using its recorded size (Cocoa %d)", key, error.errorCode)
      return bytes
    }
  }

  private func repairMissingPreviews(_ key: String, bytes: Int) throws {
    let folder = try checkedFolder(key)
    var source: Clip?
    for size in Self.sizes {
      try Task.checkCancellation()
      let url = folder.appending(path: String(size))
      if let count = try fileSize(url), count > 0, validHeader(url) { continue }
      let clip = try source ?? Clip(kind: .image, data: original(key, bytes: bytes))
      source = clip
      try makePreview(clip, size: size, folder: folder, repair: true)
    }
  }

  func diskBytes(_ key: String) throws -> Int {
    let folder: URL
    do { folder = try checkedFolder(key) } catch HistoryError.unavailable { return 0 }
    return try (["original"] + Self.sizes.map(String.init)).reduce(0) { sum, name in
      sum + (try fileSize(folder.appending(path: name)) ?? 0)
    }
  }

  func remove(_ keys: [String]) throws {
    for key in keys where UUID(uuidString: key) != nil {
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
