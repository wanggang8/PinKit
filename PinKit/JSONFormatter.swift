import Foundation

struct JSONIssue: LocalizedError {
  let line: Int
  let column: Int
  let range: NSRange

  var errorDescription: String? { tr("JSON 无效，第 %d 行，第 %d 列。", line, column) }
}

struct JSONFormatter {
  private static let maximumNestingDepth = 512

  static func format(_ source: String, compact: Bool = false) throws -> String {
    try Task.checkCancellation()
    var parser = JSONFormatter(input: Array(source.utf8), compact: compact)
    return try parser.render()
  }

  private let input: [UInt8]
  private let compact: Bool
  private var offset = 0
  private var output = [UInt8]()
  private var closers = [UInt8]()
  private var current: UInt8? { offset < input.count ? input[offset] : nil }

  private func issue() -> JSONIssue {
    let prefix = String(decoding: input[..<offset], as: UTF8.self)
    var line = 1
    var column = 1
    for character in prefix {
      if character.isNewline {
        line += 1
        column = 1
      } else {
        column += 1
      }
    }
    let location = prefix.utf16.count
    let text = String(decoding: input, as: UTF8.self) as NSString
    let range = text.rangeOfComposedCharacterSequence(at: min(location, text.length - 1))
    return JSONIssue(line: line, column: column, range: range)
  }

  private mutating func advance() throws {
    offset += 1
    if offset.isMultiple(of: 16384) { try Task.checkCancellation() }
  }

  private mutating func skipWhitespace() throws {
    while let byte = current, byte == 32 || byte == 9 || byte == 10 || byte == 13 {
      try advance()
    }
  }

  private mutating func newline() {
    guard !compact else { return }
    output.append(UInt8(ascii: "\n"))
    output.append(contentsOf: repeatElement(UInt8(ascii: " "), count: closers.count * 2))
  }

  private mutating func punctuation(_ byte: UInt8) throws {
    guard current == byte else { throw issue() }
    output.append(byte)
    try advance()
    try skipWhitespace()
  }

  private mutating func render() throws -> String {
    try skipWhitespace()
    guard current != nil else { throw UtilityError.empty }
    output.reserveCapacity(input.count)
    while true {
      if let closer = closers.last {
        newline()
        if closer == UInt8(ascii: "}") {
          try string()
          try punctuation(UInt8(ascii: ":"))
          if !compact { output.append(UInt8(ascii: " ")) }
        }
      }
      let start = offset
      switch current {
      case UInt8(ascii: "{"), UInt8(ascii: "["):
        guard closers.count < Self.maximumNestingDepth else { throw issue() }
        let opener = input[offset]
        let closer = opener == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]")
        try punctuation(opener)
        if current != closer {
          closers.append(closer)
          continue
        }
        try punctuation(closer)
      case UInt8(ascii: "\""): try string()
      default:
        switch current {
        case UInt8(ascii: "t"): try literal("true")
        case UInt8(ascii: "f"): try literal("false")
        case UInt8(ascii: "n"): try literal("null")
        default: try number()
        }
        output.append(contentsOf: input[start..<offset])
        try skipWhitespace()
      }
      while let closer = closers.last, current == closer {
        closers.removeLast()
        newline()
        try punctuation(closer)
      }
      if closers.isEmpty { break }
      try punctuation(UInt8(ascii: ","))
    }
    guard current == nil else { throw issue() }
    try Task.checkCancellation()
    return String(decoding: output, as: UTF8.self)
  }

  private mutating func literal(_ word: String) throws {
    for byte in word.utf8 {
      guard current == byte else { throw issue() }
      try advance()
    }
  }

  private mutating func digits() throws {
    let start = offset
    while let byte = current, (48...57).contains(byte) { try advance() }
    guard offset > start else { throw issue() }
  }

  private mutating func number() throws {
    if current == UInt8(ascii: "-") { try advance() }
    if current == UInt8(ascii: "0") { try advance() } else { try digits() }
    if current == UInt8(ascii: ".") {
      try advance()
      try digits()
    }
    if current == UInt8(ascii: "e") || current == UInt8(ascii: "E") {
      try advance()
      if current == UInt8(ascii: "+") || current == UInt8(ascii: "-") { try advance() }
      try digits()
    }
  }

  private mutating func string() throws {
    let start = offset
    try literal("\"")
    while let byte = current, byte >= 32 {
      try advance()
      if byte == UInt8(ascii: "\"") {
        output.append(contentsOf: input[start..<offset])
        try skipWhitespace()
        return
      }
      if byte == UInt8(ascii: "\\") {
        guard let escape = current else { throw issue() }
        if escape == UInt8(ascii: "u") {
          let value = try unicodeEscape()
          if (0xD800...0xDBFF).contains(value) {
            try literal("\\")
            guard (0xDC00...0xDFFF).contains(try unicodeEscape()) else { throw issue() }
          } else if (0xDC00...0xDFFF).contains(value) {
            throw issue()
          }
        } else {
          guard "\"\\/bfnrt".utf8.contains(escape) else { throw issue() }
          try advance()
        }
      }
    }
    throw issue()
  }

  private mutating func unicodeEscape() throws -> Int {
    try literal("u")
    var value = 0
    for _ in 0..<4 {
      guard let byte = current, let digit = Character(Unicode.Scalar(byte)).hexDigitValue else {
        throw issue()
      }
      value = value * 16 + digit
      try advance()
    }
    return value
  }
}
