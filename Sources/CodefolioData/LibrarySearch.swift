import Foundation

public struct LibrarySearch {
  public enum Field: String, CaseIterable {
    case all, title, content, tags, language
  }

  public enum FilterKind: String {
    case folder, tag, language
  }

  private let settings: Settings
  private let filters: [Filter]
  private let expression: Expression?

  public init(_ query: String, field: Field = .all, fullText: Bool = true, ignoreCase: Bool = true,
              fuzzy: Bool = true) {
    settings = Settings(field: field, fullText: fullText, ignoreCase: ignoreCase)
    var restrictions: [Filter] = []
    var words: [Token] = []
    for token in Self.tokenize(query, advanced: !fuzzy) {
      if case let .word(value, _, startsWithQuote) = token,
         !startsWithQuote, value.lowercased().hasPrefix("in:") {
        let value = String(value.dropFirst(3))
        if !value.isEmpty { restrictions.append(Filter(value)) }
      } else {
        words.append(token)
      }
    }
    filters = restrictions
    var parser = Parser(tokens: words, fuzzy: fuzzy)
    expression = parser.parseOr()
  }

  public var isActive: Bool { expression != nil || !filters.isEmpty }
  public var usesFolderFilters: Bool { filters.contains { $0.kind == nil || $0.kind == .folder } }

  public func score(_ entry: Entry, folderNames: [String] = []) -> Int? {
    guard filters.allSatisfy({ $0.matches(entry, folderNames: folderNames) }) else { return nil }
    guard let expression else { return 0 }
    return expression.score(in: entry, settings: settings)
  }

  public static func filterToken(_ kind: FilterKind, value: String) -> String {
    let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return "in:\(kind.rawValue):\"\(escaped)\""
  }

  private struct Settings {
    let field: Field
    let fullText: Bool
    let ignoreCase: Bool
  }

  private struct Filter {
    let kind: FilterKind?
    let value: String

    init(_ input: String) {
      let parts = input.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      if parts.count == 2, let kind = FilterKind(rawValue: parts[0].lowercased()) {
        self.kind = kind
        value = SnippetTags.key(String(parts[1]))
      } else {
        kind = nil
        value = SnippetTags.key(input)
      }
    }

    func matches(_ entry: Entry, folderNames: [String]) -> Bool {
      let tag = (kind == nil || kind == .tag) && entry.tags.contains { SnippetTags.key($0) == value }
      let language = (kind == nil || kind == .language) && entry.fragments.contains { SnippetTags.key($0.language) == value }
      let folder = (kind == nil || kind == .folder) && folderNames.contains { SnippetTags.key($0) == value }
      return tag || language || folder
    }
  }

  private enum Token: Equatable {
    case word(String, quoted: Bool, startsWithQuote: Bool), and, or, not, open, close
  }

  private static func tokenize(_ text: String, advanced: Bool) -> [Token] {
    var result: [Token] = []
    var word = ""
    var quoted = false
    var startsWithQuote = false
    var insideQuote = false
    var escaped = false
    func emitWord() {
      defer {
        word = ""
        quoted = false
        startsWithQuote = false
      }
      guard !word.isEmpty else { return }
      switch (advanced && !quoted, word) {
      case (true, "AND"): result.append(.and)
      case (true, "OR"): result.append(.or)
      case (true, "NOT"): result.append(.not)
      default: result.append(.word(word, quoted: quoted, startsWithQuote: startsWithQuote))
      }
    }

    for character in text {
      if escaped {
        if character != "\"" && character != "\\" { word.append("\\") }
        word.append(character)
        escaped = false
      } else if insideQuote {
        if character == "\\" { escaped = true }
        else if character == "\"" { insideQuote = false }
        else { word.append(character) }
      } else {
        switch character {
        case "\"":
          if word.isEmpty && !quoted { startsWithQuote = true }
          insideQuote = true
          quoted = true
        case _ where character.isWhitespace: emitWord()
        case "(" where advanced: emitWord(); result.append(.open)
        case ")" where advanced: emitWord(); result.append(.close)
        case "&" where advanced: emitWord(); result.append(.and)
        case "|" where advanced: emitWord(); result.append(.or)
        case "!" where advanced: emitWord(); result.append(.not)
        default: word.append(character)
        }
      }
    }
    if escaped { word.append("\\") }
    emitWord()
    return result
  }

  private struct Parser {
    let tokens: [Token]
    let fuzzy: Bool
    private var index = 0
    private var current: Token? { tokens.indices.contains(index) ? tokens[index] : nil }

    init(tokens: [Token], fuzzy: Bool) {
      self.tokens = tokens
      self.fuzzy = fuzzy
    }

    mutating func parseOr(depth: Int = 0) -> Expression? {
      var alternatives: [Expression] = []
      while true {
        if let group = parseAnd(depth: depth) { alternatives.append(group) }
        guard current == .or else { break }
        index += 1
      }
      return alternatives.count > 1 ? .any(alternatives) : alternatives.first
    }

    private mutating func parseAnd(depth: Int) -> Expression? {
      var matches: [Expression] = []
      while let current, current != .or && current != .close {
        if current == .and {
          index += 1
          continue
        }
        if current == .not {
          index += 1
          let term = parseAtom(depth: depth)
          if matches.isEmpty { matches.append(.noMatch) }
          else if let term { matches.append(.not(term)) }
        } else if let term = parseAtom(depth: depth) {
          matches.append(term)
        }
      }
      return matches.count > 1 ? .all(matches) : matches.first
    }

    private mutating func parseAtom(depth: Int) -> Expression? {
      guard let token = current, token != .close && token != .or else { return nil }
      index += 1
      if case let .word(value, quoted, _) = token { return .word(Term(value, quoted: quoted, fuzzy: fuzzy)) }
      if token == .open && depth < 32 {
        let group = parseOr(depth: depth + 1)
        if current == .close { index += 1 }
        return group
      }
      return nil
    }
  }

  private indirect enum Expression {
    case word(Term), all([Expression]), any([Expression]), not(Expression), noMatch

    func score(in entry: Entry, settings: Settings) -> Int? {
      switch self {
      case let .word(term): return term.score(in: entry, settings: settings)
      case let .all(terms):
        var sum = 0
        for term in terms {
          guard let result = term.score(in: entry, settings: settings) else { return nil }
          sum += result
        }
        return sum
      case let .any(terms):
        return terms.compactMap { $0.score(in: entry, settings: settings) }.max()
      case let .not(term): return term.score(in: entry, settings: settings) == nil ? 0 : nil
      case .noMatch: return nil
      }
    }
  }

  private struct Term {
    let value: String
    let leftBoundary: Bool
    let rightBoundary: Bool

    init(_ input: String, quoted: Bool, fuzzy: Bool) {
      if !quoted && !fuzzy && input.contains(where: { $0 != "*" }) {
        value = input.trimmingCharacters(in: CharacterSet(charactersIn: "*"))
        leftBoundary = !input.hasPrefix("*")
        rightBoundary = !input.hasSuffix("*")
      } else {
        value = input
        leftBoundary = false
        rightBoundary = false
      }
    }

    func score(in entry: Entry, settings: Settings) -> Int? {
      if settings.field == .all || settings.field == .title {
        if let quality = quality(entry.title, ignoreCase: settings.ignoreCase) { return 40 + quality }
        if settings.field == .title { return nil }
      }
      if settings.field == .all || settings.field == .tags {
        if let match = entry.tags.compactMap({ quality($0, ignoreCase: settings.ignoreCase) }).max() {
          return 25 + match
        }
        if settings.field == .tags { return nil }
      }
      if settings.field == .all || settings.field == .language {
        if let match = entry.fragments.compactMap({ quality($0.language, ignoreCase: settings.ignoreCase) }).max() {
          return 15 + match
        }
        if settings.field == .language { return nil }
      }
      if settings.field == .all {
        if entry.fragments.contains(where: { quality($0.title, ignoreCase: settings.ignoreCase) != nil }) { return 12 }
        guard settings.fullText else { return nil }
        if entry.fragments.contains(where: { fragment in
          quality(fragment.note, ignoreCase: settings.ignoreCase) != nil ||
            fragment.attachments.contains { quality($0.name, ignoreCase: settings.ignoreCase) != nil }
        }) { return 8 }
      }
      return entry.fragments.contains { matchesContent($0.content, ignoreCase: settings.ignoreCase) } ? 4 : nil
    }

    private func matchesContent(_ text: String, ignoreCase: Bool) -> Bool {
      // Body hits all have the same score. Only whole-word searches need the surrounding characters.
      if !leftBoundary && !rightBoundary, let hit = text.longASCIIMatch(value, ignoreCase: ignoreCase) {
        return hit
      }
      return quality(text, ignoreCase: ignoreCase) != nil
    }

    private func quality(_ text: String, ignoreCase: Bool) -> Int? {
      let options: String.CompareOptions = ignoreCase ? [.caseInsensitive] : []
      var start = text.startIndex
      while start < text.endIndex, let found = text.range(of: value, options: options, range: start..<text.endIndex) {
        let beginsWord = found.lowerBound == text.startIndex || !isWord(text[text.index(before: found.lowerBound)])
        let endsWord = found.upperBound == text.endIndex || !isWord(text[found.upperBound])
        if (!leftBoundary || beginsWord) && (!rightBoundary || endsWord) {
          if found.lowerBound == text.startIndex { return found.upperBound == text.endIndex ? 8 : 5 }
          return beginsWord ? 3 : 1
        }
        start = found.upperBound
      }
      return nil
    }

    private func isWord(_ character: Character) -> Bool {
      character.isLetter || character.isNumber || character == "_"
    }
  }
}

extension String {
  /// Restrict literal matching to ASCII so Unicode searches keep their original comparison rules.
  func longASCIIMatch(_ term: String, ignoreCase: Bool) -> Bool? {
    guard utf8.count >= 128, term.utf8.allSatisfy({ $0 < 128 }), utf8.allSatisfy({ $0 < 128 }) else { return nil }
    let source = ignoreCase ? lowercased() : self
    let needle = ignoreCase ? term.lowercased() : term
    return source.range(of: needle, options: .literal) != nil
  }
}
