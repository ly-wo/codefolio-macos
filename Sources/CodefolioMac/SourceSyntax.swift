import Foundation

enum SourceSyntax {
  struct Token {
    let range: NSRange
    let category: SyntaxCategory
  }

  private static let common = try! NSRegularExpression(
    pattern: #"//[^\n]*|/\*[\s\S]*?(?:\*/|$)|#[^\n]*|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|\b\d+(?:\.\d+)?\b|@[\w]+|[+\-*/=<>!&|%]+|[.,:;(){}\[\]]|\b[\p{L}_][\p{L}\p{N}_]*\b"#
  )
  private static let css = try! NSRegularExpression(
    pattern: #"/\*[\s\S]*?(?:\*/|$)|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|#[\da-fA-F]{3,8}\b|(?<![\w.])-?(?:\d*\.\d+|\d+)(?:%|[a-zA-Z]+)?|@[\w-]+|--[\w-]+|[-\w]+(?=\s*:)|[-\w]+(?=\s*\()|[.,:;(){}\[\]]"#
  )
  private static let keywords: Set<String> = [
    "let", "var", "const", "func", "fun", "class", "struct", "enum", "return", "if", "else", "try", "await",
    "async", "for", "while", "import", "def", "select", "from", "where", "insert", "update", "join", "public",
    "private", "static", "switch", "case", "guard", "do", "catch", "raise", "throw", "type", "interface"
  ]
  private static let fence = try! NSRegularExpression(pattern: #"(?m)^ {0,3}((?:\x60{3,}|~{3,}))([^\r\n]*)"#)

  static func tokens(in text: String, css isCSS: Bool = false) -> [Token] {
    let source = text as NSString
    let regex = isCSS ? css : common
    return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { match in
      let word = source.substring(with: match.range)
      let category: SyntaxCategory
      if isCSS, word.hasPrefix("#") { category = .literal }
      else if isCSS, word.first?.isNumber == true || word.hasPrefix("-") && word.dropFirst().first?.isNumber == true
        || word.hasPrefix(".") && word.dropFirst().first?.isNumber == true { category = .number }
      else if isCSS, word.hasPrefix("--") { category = .keyword }
      else {
        let base = SyntaxCategory.classify(word)
        category = base == .keyword && !isCSS && !keywords.contains(word.lowercased()) ? .name : base
      }
      return Token(range: match.range, category: category)
    }
  }

  static func markdownCode(in text: String) -> [NSRange] {
    let source = text as NSString
    guard source.length <= 120_000 else { return [] }
    var current: (marker: String, start: Int)?
    var ranges: [NSRange] = []
    for line in fence.matches(in: text, range: NSRange(location: 0, length: source.length)) {
      let marker = source.substring(with: line.range(at: 1))
      let suffix = source.substring(with: line.range(at: 2))
      if let opened = current {
        if marker.hasPrefix(opened.marker) && suffix.trimmingCharacters(in: .whitespaces).isEmpty {
          ranges.append(NSRange(location: opened.start, length: NSMaxRange(line.range) - opened.start))
          current = nil
        }
      } else { current = (marker, line.range.location) }
    }
    if let opened = current { ranges.append(NSRange(location: opened.start, length: source.length - opened.start)) }
    return ranges
  }
}
