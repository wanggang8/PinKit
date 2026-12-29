import Foundation

struct HistoryLimits: Codable, Equatable, Sendable {
  var count = 1000
  var mebibytes = 500
  var days = 30

  static let counts = [100, 500, 1000, 5000, 10000]
  static let sizes = [200, 500, 1024, 5120]
  static let periods = [7, 30, 90, 0]
  var valid: Bool {
    Self.counts.contains(count) && Self.sizes.contains(mebibytes) && Self.periods.contains(days)
  }
  var bytes: Int { mebibytes * 1024 * 1024 }
}

enum HistoryFormat: Int, Sendable, CaseIterable {
  case plain, link, color, json, code

  static func classify(_ text: String) -> Self {
    let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasPrefix("#"), [4, 5, 7, 9].contains(s.utf8.count), s.dropFirst().allSatisfy(\.isHexDigit)
    {
      return .color
    }
    if let url = URL(string: s, encodingInvalidCharacters: false),
      ["https", "http"].contains(url.scheme?.lowercased()), url.host != nil
    {
      return .link
    }
    if s.first == "{" || s.first == "[" {
      if (try? JSONSerialization.jsonObject(with: Data(s.utf8))) != nil { return .json }
    }
    if [
      "func ", "class ", "def ", "import ", "const ", "let ", "var ", "function ", "public ", "#!/",
      "SELECT ", "fn ", "struct ",
    ].contains(where: s.hasPrefix) || s.contains(" => ") {
      return .code
    }
    return .plain
  }

  var name: String {
    switch self {
    case .plain: tr("文本")
    case .color: tr("颜色")
    case .json: "JSON"
    case .link: tr("链接")
    case .code: tr("代码")
    }
  }
  var icon: String {
    switch self {
    case .plain: "text.alignleft"
    case .link: "link"
    case .color: "paintpalette"
    case .json: "curlybraces"
    case .code: "chevron.left.forwardslash.chevron.right"
    }
  }
}

extension Clip {
  static func files(_ urls: [URL]) throws -> Clip {
    guard !urls.isEmpty,
      urls.allSatisfy({ $0.isFileURL && ($0.host ?? "").isEmpty && $0.path.hasPrefix("/") })
    else { throw ClipboardError.changed }
    return Clip(kind: .files, data: try JSONEncoder().encode(urls.map(\.absoluteString)))
  }

  var fileURLs: [URL] {
    guard kind == .files, let names = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    let urls = names.compactMap { URL(string: $0) }
    guard urls.count == names.count,
      urls.allSatisfy({ $0.isFileURL && ($0.host ?? "").isEmpty && $0.path.hasPrefix("/") })
    else { return [] }
    return urls
  }

  var searchableText: String {
    switch kind {
    case .text: text ?? ""
    case .files: fileURLs.map(\.path).joined(separator: "\n")
    case .image, .capture: recognized ?? ""
    }
  }
}
