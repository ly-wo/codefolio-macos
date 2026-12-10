import Foundation

public func identifier() -> String { UUID().uuidString.lowercased() }
public func timestamp() -> String { Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(.now) }

public enum SnippetTags {
  public static func key(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
  }

  public static func unique(_ names: [String]) -> [String] {
    var seen = Set<String>()
    return names.filter {
      let value = key($0)
      return !value.isEmpty && seen.insert(value).inserted
    }
  }

  public static func mergeDraft(_ draft: [String], original: [String], current: [String]) -> [String] {
    let before = Set(original.map(key))
    let after = Set(draft.map(key))
    let removed = before.subtracting(after)
    return unique(current.filter { !removed.contains(key($0)) } + draft.filter { !before.contains(key($0)) })
  }
}

public struct Attachment: Codable, Identifiable, Equatable, Sendable {
  public var id: String { name + "\u{0}" + String(data.count) }
  public var name: String
  public var data: Data
  public init(name: String, data: Data) { self.name = name; self.data = data }
}

public struct Fragment: Codable, Identifiable, Equatable, Sendable {
  public var id = identifier()
  public var title = ""
  public var language = "Plain text"
  public var content = ""
  public var note = ""
  public var attachments: [Attachment] = []
  public init(title: String = "", language: String = "Plain text", content: String = "") {
    self.title = title; self.language = language; self.content = content
  }
  public var label: String { title.isEmpty ? language : title }
}

public struct Entry: Codable, Identifiable, Equatable, Sendable {
  public var id = identifier()
  public var title = ""
  public var kind = "snippet"
  public var folder: String?
  public var tags: [String] = []
  public var fragments = [Fragment()]
  public var starred = false
  public var pinned: Bool?
  public var deleted = false
  public var rule = ""
  public var conflictOf: String?
  public var modified = timestamp()
  public var version: Int?
  public init(title: String = "", kind: String = "snippet", folder: String? = nil,
              fragments: [Fragment] = [Fragment()]) {
    self.title = title; self.kind = kind; self.folder = folder; self.fragments = fragments
  }

  public var isPinned: Bool { pinned == true }

  public func matches(_ query: String) -> Bool {
    matches(terms: Self.searchTerms(query))
  }

  static func searchTerms(_ query: String) -> [String] {
    query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
  }

  func matches(terms: [String]) -> Bool {
    guard !terms.isEmpty else { return true }
    // Terms contain no whitespace, so each match is entirely within one field.
    var remaining = terms
    func check(_ text: String) {
      guard !text.isEmpty, !remaining.isEmpty else { return }
      let folded = text.lowercased()
      remaining.removeAll { term in
        folded.longASCIIMatch(term, ignoreCase: false) ?? folded.contains(term)
      }
    }
    check(title)
    for tag in tags { check(tag) }
    for part in fragments where !remaining.isEmpty {
      check(part.title)
      check(part.language)
      check(part.note)
      check(part.content)
    }
    return remaining.isEmpty
  }

  public func withNewIdentity() -> Entry {
    var copy = self
    copy.id = identifier()
    copy.version = nil
    copy.modified = timestamp()
    return copy
  }

  public var localDate: Date? {
    try? Date(modified, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))
  }
}

public let languages = [
  "Plain text", "Markdown", "Shell", "Swift", "Kotlin", "Python", "JavaScript",
  "TypeScript", "HTML", "CSS", "JSON", "YAML", "Go", "Rust", "SQL", "Java", "C", "C++", "C#", "Ruby", "PHP", "Dart",
]

public enum LibraryError: LocalizedError {
  case invalidTitle, oversized, unsupported, invalidEndpoint, invalidToken, wrongLibrary, invalidReply, http(Int)
  public var errorDescription: String? {
    switch self {
    case .invalidTitle: return "标题须为 1 至 256 个字符。"
    case .oversized: return "附件须小于 1 MB，条目须小于 6 MB。"
    case .unsupported: return "请选择有效的 Codefolio 资料库备份。"
    case .invalidEndpoint: return "请输入有效的 HTTPS 同步地址。"
    case .invalidToken: return "同步密钥须至少 32 个 ASCII 字符。"
    case .wrongLibrary: return "本机已绑定其他资料库。"
    case .invalidReply: return "同步服务返回了无效的确认。"
    case let .http(code): return "同步请求失败（HTTP \(code)）。"
    }
  }
}
