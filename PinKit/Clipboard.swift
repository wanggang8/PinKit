import AppKit
import ImageIO
import UniformTypeIdentifiers

struct Clip: Sendable, Equatable {
  enum Kind: Int, Sendable {
    case text, image, capture, files
    var isImage: Bool { self == .image || self == .capture }
  }
  let kind: Kind
  let data: Data
  var created = Date()
  var canRecord = true
  var source: String?
  var recognized: String?
  var hasFullRecognition = false
  var indexableCapture = false
  static func text(_ string: String) -> Clip { Clip(kind: .text, data: Data(string.utf8)) }
  var text: String? { kind == .text ? String(data: data, encoding: .utf8) : nil }

  // Bound full decodes to one DCI 8K frame, independent of compressed file size.
  static let maximumPixels = 8192 * 4320
  static func source(_ data: Data) throws -> (image: CGImageSource, size: CGSize) {
    guard
      let source = CGImageSourceCreateWithData(
        data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0
    else { throw CaptureError.render }
    guard width <= Self.maximumPixels / height else { throw ClipboardError.tooLarge }
    return (source, CGSize(width: width, height: height))
  }

  func image(maxSize: Int? = nil) throws -> CGImage {
    guard kind.isImage else { throw CaptureError.render }
    return try Self.decode(source: Self.source(data).image, maxSize: maxSize, orient: true)
  }

  static func decode(source: CGImageSource, maxSize: Int? = nil, orient: Bool = false) throws
    -> CGImage
  {
    if let maxSize {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: orient,
        kCGImageSourceThumbnailMaxPixelSize: maxSize,
      ]
      guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
      else { throw CaptureError.render }
      return image
    }
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      throw CaptureError.render
    }
    return image
  }
}

enum ClipboardError: LocalizedError {
  case noImage, restricted, changed, tooLarge, missingFile
  var errorDescription: String? {
    switch self {
    case .missingFile: tr("文件已移动或无法访问，剪贴板未更改。")
    case .tooLarge: tr("图片像素过多，请先缩小图片。")
    case .noImage: tr("剪贴板里没有可用的图片。请先复制图片或框选截图。")
    case .restricted: tr("无法读取剪贴板。请在系统设置中检查拾屏的粘贴权限。")
    case .changed: tr("剪贴板内容已变化，请重新选择。")
    }
  }
}

enum ClipboardPayload: Sendable {
  case ready(Clip)
  case tiff(Data, canRecord: Bool, source: String? = nil)

  func resolve() async throws -> Clip {
    switch self {
    case .ready(let clip): return clip
    case .tiff(let data, let allowed, let source):
      try Task.checkCancellation()
      return try autoreleasepool {
        let image = try Clip.decode(source: Clip.source(data).image)
        try Task.checkCancellation()
        return Clip(
          kind: .image, data: try Renderer.encodePNG(image), canRecord: allowed, source: source)
      }
    }
  }
}

@MainActor
protocol ClipboardBacking: AnyObject {
  var name: NSPasteboard.Name { get }
  var changeCount: Int { get }
  var pasteboardItems: [NSPasteboardItem]? { get }
  @available(macOS 15.4, *)
  var accessBehavior: NSPasteboard.AccessBehavior { get }
  @discardableResult func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int
  func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool
}

extension NSPasteboard: ClipboardBacking {}

@MainActor
final class Clipboard {
  let board: any ClipboardBacking
  private(set) var ownChange: Int?
  private static let captureType = NSPasteboard.PasteboardType("io.github.wanggang8.pinkit.capture")
  private var ownCapture: Date?
  var onCopy: (Clip) -> Void = { _ in }
  var recordFiles = false
  var exclusions: Set<String> = []

  init(_ board: any ClipboardBacking = NSPasteboard.general) { self.board = board }

  func copy(_ clip: Clip, record: Bool = true) throws {
    let item = NSPasteboardItem()
    guard !clip.data.isEmpty else { throw CaptureError.render }
    var items = [item]
    if clip.kind == .files {
      let urls = clip.fileURLs
      guard !urls.isEmpty, urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) })
      else {
        throw ClipboardError.missingFile
      }
      items = try urls.map { url in
        let file = NSPasteboardItem()
        guard file.setString(url.absoluteString, forType: .fileURL) else {
          throw CaptureError.clipboard
        }
        return file
      }
    } else if clip.kind == .text {
      guard let text = clip.text, item.setString(text, forType: .string) else {
        throw CaptureError.clipboard
      }
    } else {
      guard item.setData(clip.data, forType: .png) else { throw CaptureError.render }
    }
    if clip.kind == .capture && !item.setData(Data(), forType: Self.captureType) {
      throw CaptureError.clipboard
    }
    for item in items where !clip.canRecord {
      guard item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")) else {
        throw CaptureError.clipboard
      }
    }
    board.prepareForNewContents(with: .currentHostOnly)
    guard board.writeObjects(items) else { throw CaptureError.clipboard }
    ownChange = board.changeCount
    ownCapture = clip.kind == .capture ? clip.created : nil
    if record { onCopy(clip) }
  }

  private static let passwordManagers: Set<String> = [
    "com.apple.passwords", "com.apple.passwords.menubarextra", "com.1password.1password",
    "com.bitwarden.desktop", "org.keepassxc.keepassxc",
  ]
  private static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")

  static func allowed(
    _ item: NSPasteboardItem, excluding: Set<String>, file: Bool = false, frontmost: String? = nil
  ) -> Bool {
    let blocked: Set<String> = [
      "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
      "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
    ]
    guard file || !item.types.contains(.fileURL) else { return false }
    guard !item.types.contains(where: { blocked.contains($0.rawValue) }) else { return false }
    if let frontmost, passwordManagers.contains(frontmost.lowercased()) { return false }
    guard let source = item.string(forType: sourceType)?.lowercased(), !source.isEmpty else {
      return excluding.isEmpty
    }
    return !passwordManagers.contains(source) && !excluding.contains(source)
  }

  func snapshot(manualPin: Bool) throws -> ClipboardPayload? {
    if board.name == .general, #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny {
      throw ClipboardError.restricted
    }
    let count = board.changeCount
    guard let items = board.pasteboardItems, let item = items.first else {
      return nil
    }
    let frontmost =
      board.name == .general && count != ownChange
      ? NSWorkspace.shared.frontmostApplication?.bundleIdentifier : nil
    func origin() -> String? {
      if let id = item.string(forType: Self.sourceType), !id.isEmpty {
        return String(id.prefix(255))
      }
      return frontmost
    }
    if !manualPin, recordFiles, item.types.contains(.fileURL) {
      guard
        items.allSatisfy({
          $0.types.contains(.fileURL)
            && Self.allowed($0, excluding: exclusions, file: true, frontmost: frontmost)
        })
      else { return nil }
      let urls = items.compactMap { $0.string(forType: .fileURL).flatMap { URL(string: $0) } }
      guard urls.count == items.count else { return nil }
      var clip = try Clip.files(urls)
      clip.source = origin()
      guard board.changeCount == count else { throw ClipboardError.changed }
      return .ready(clip)
    }
    guard items.count == 1 else { return nil }
    let allowed = Self.allowed(
      item, excluding: count == ownChange ? [] : exclusions, frontmost: frontmost)
    let capture = item.types.contains(Self.captureType)
    guard manualPin || (allowed && !capture) else { return nil }
    let source = manualPin ? nil : origin()
    let result: ClipboardPayload
    if let png = item.data(forType: .png) {
      result = .ready(
        Clip(
          kind: capture ? .capture : .image, data: png,
          created: count == ownChange ? (ownCapture ?? Date()) : Date(), canRecord: allowed,
          source: source))
    } else if let tiff = item.data(forType: .tiff) {
      result = .tiff(tiff, canRecord: allowed, source: source)
    } else if !manualPin, let text = item.string(forType: .string), !text.isEmpty {
      var clip = Clip.text(text)
      clip.source = source
      result = .ready(clip)
    } else {
      return nil
    }
    guard board.changeCount == count else { throw ClipboardError.changed }
    return result
  }

  func readForPin() async throws -> Clip {
    let count = board.changeCount
    guard let payload = try snapshot(manualPin: true) else { throw ClipboardError.noImage }
    let result: Clip
    switch payload {
    case .ready(let clip): result = clip
    case .tiff: result = try await payload.resolve()
    }
    try Task.checkCancellation()
    guard count == board.changeCount else { throw ClipboardError.changed }
    return result
  }
}

@MainActor
func showError(_ error: Error, title: String) {
  let alert = NSAlert()
  alert.window.level = .pinKitDialog
  alert.messageText = title
  alert.informativeText = error.localizedDescription
  alert.runModal()
}
