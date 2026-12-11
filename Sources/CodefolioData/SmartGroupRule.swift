import Foundation

/// Portable smart group predicate stored in the existing string-valued Entry.rule.
public indirect enum SmartGroupRule: Codable, Hashable, Sendable {
  public enum Mode: String, Codable, CaseIterable, Sendable { case all, any, none }
  public enum Field: String, Codable, CaseIterable, Sendable {
    case title, content, note, tag, language, fragmentTitle, folder, attachment, keywords, starred, pinned, fragmentCount, modified

    public var operators: [Op] {
      switch self {
      case .keywords: return [.words]
      case .starred, .pinned: return [.yes, .no]
      case .fragmentCount: return [.equals, .greater, .less]
      case .modified: return [.withinDays, .olderThanDays]
      default: return [.contains, .notContains, .equals, .notEquals, .beginsWith, .endsWith, .isEmpty, .notEmpty]
      }
    }
  }
  public enum Op: String, Codable, CaseIterable, Sendable {
    case contains, notContains, equals, notEquals, beginsWith, endsWith, isEmpty, notEmpty, words, yes, no, greater, less, withinDays, olderThanDays
  }

  case group(Mode, [SmartGroupRule])
  case condition(Field, Op, String)

  public static let prefix = "@codefolio/rules-v1:"

  public static func isStructured(_ stored: String) -> Bool {
    let family = "@codefolio/rules-v"
    guard stored.hasPrefix(family) else { return false }
    let suffix = stored.utf8.dropFirst(family.utf8.count)
    let version = suffix.prefix { (48...57).contains($0) }
    return !version.isEmpty && suffix.dropFirst(version.count).first == 58
  }

  public init?(stored: String) {
    guard stored.hasPrefix(Self.prefix) else {
      guard !Self.isStructured(stored) else { return nil }
      self = .group(.all, [.condition(.keywords, .words, stored)])
      return
    }
    let data = Data(stored.dropFirst(Self.prefix.count).utf8)
    guard let parsed = try? JSONDecoder().decode(Self.self, from: data), parsed.isValid else { return nil }
    self = parsed
  }

  public func stored() throws -> String {
    guard isValid else { throw InvalidRule() }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return Self.prefix + String(decoding: try encoder.encode(self), as: UTF8.self)
  }

  private struct InvalidRule: LocalizedError {
    var errorDescription: String? { "智能群组的条件不完整或格式不受支持。" }
  }
  private enum Keys: String, CodingKey { case mode, children, field, op, value }

  // CodingKeys would otherwise silently drop extra members and run only part of a future predicate.
  private struct WireKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }

  public init(from decoder: Decoder) throws {
    let keys = try decoder.container(keyedBy: WireKey.self).allKeys
    guard keys.allSatisfy({ Keys(rawValue: $0.stringValue) != nil }) else { throw InvalidRule() }
    let c = try decoder.container(keyedBy: Keys.self)
    if c.contains(.mode) {
      guard !c.contains(.field), !c.contains(.op), !c.contains(.value) else { throw InvalidRule() }
      self = .group(try c.decode(Mode.self, forKey: .mode), try c.decode([Self].self, forKey: .children))
    } else {
      guard !c.contains(.children) else { throw InvalidRule() }
      self = .condition(try c.decode(Field.self, forKey: .field), try c.decode(Op.self, forKey: .op),
                        try c.decode(String.self, forKey: .value))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: Keys.self)
    switch self {
    case let .group(mode, children):
      try c.encode(mode, forKey: .mode)
      try c.encode(children, forKey: .children)
    case let .condition(field, op, value):
      try c.encode(field, forKey: .field)
      try c.encode(op, forKey: .op)
      try c.encode(value, forKey: .value)
    }
  }

  private static func number(_ value: String) -> Int? {
    let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
    return Int(text)
  }

  public var isValid: Bool {
    switch self {
    case let .group(_, children): return !children.isEmpty && children.allSatisfy(\.isValid)
    case let .condition(field, op, value):
      guard field.operators.contains(op) else { return false }
      switch field {
      case .modified: return Self.number(value).map { $0 > 0 } ?? false
      case .fragmentCount: return Self.number(value) != nil
      default:
        switch op {
        case .yes, .no, .isEmpty, .notEmpty, .words: return true
        default: return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
      }
    }
  }

  public var usesFolderNames: Bool {
    switch self {
    case let .group(_, children): return children.contains(where: \.usesFolderNames)
    case let .condition(field, _, _): return field == .folder
    }
  }

  public func matches(_ entry: Entry, folderNames: [String]) -> Bool {
    isValid && evaluate(entry, folderNames: folderNames, now: Date.now)
  }

  /// LibraryListing caches validated trees and invokes this directly for each candidate.
  func evaluate(_ entry: Entry, folderNames: [String], now: Date) -> Bool {
    switch self {
    case let .group(mode, children):
      func match(_ child: Self) -> Bool { child.evaluate(entry, folderNames: folderNames, now: now) }
      switch mode {
      case .all: return children.allSatisfy(match)
      case .any: return children.contains(where: match)
      case .none: return !children.contains(where: match)
      }
    case let .condition(field, op, value):
      switch field {
      case .keywords: return entry.matches(value)
      case .starred: return entry.starred == (op == .yes)
      case .pinned: return entry.isPinned == (op == .yes)
      case .modified:
        guard let days = Self.number(value),
              let date = entry.localDate ?? (try? Date.ISO8601FormatStyle().parse(entry.modified)) else { return false }
        let age = now.timeIntervalSince(date)
        let threshold = Double(days) * 86_400
        return op == .withinDays ? age >= 0 && age <= threshold : age > threshold
      case .fragmentCount:
        guard let count = Self.number(value) else { return false }
        switch op {
        case .greater: return entry.fragments.count > count
        case .less: return entry.fragments.count < count
        default: return entry.fragments.count == count
        }
      default: return Self.matchText(values: Self.values(field, entry: entry, folderNames: folderNames), op: op, value: value)
      }
    }
  }

  private static func values(_ field: Field, entry: Entry, folderNames: [String]) -> [String] {
    switch field {
    case .title: return [entry.title]
    case .content: return entry.fragments.map(\.content)
    case .note: return entry.fragments.map(\.note)
    case .fragmentTitle: return entry.fragments.map(\.title)
    case .language: return entry.fragments.map(\.language)
    case .attachment: return entry.fragments.flatMap { $0.attachments.map(\.name) }
    case .tag: return entry.tags
    case .folder: return folderNames
    default: return []
    }
  }

  private static func matchText(values: [String], op: Op, value: String) -> Bool {
    if op == .isEmpty || op == .notEmpty {
      let empty = values.allSatisfy(\.isEmpty)
      return op == .isEmpty ? empty : !empty
    }
    let needle = value.lowercased()
    let hit = values.contains { raw in
      let text = raw.lowercased()
      switch op {
      case .contains, .notContains: return text.longASCIIMatch(needle, ignoreCase: false) ?? text.contains(needle)
      case .equals, .notEquals: return text == needle
      case .beginsWith: return text.hasPrefix(needle)
      case .endsWith: return text.hasSuffix(needle)
      default: return false
      }
    }
    return op == .notContains || op == .notEquals ? !hit : hit
  }
}
