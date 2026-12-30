import AppKit
import SwiftUI

enum SyntaxCategory: String, CaseIterable, Identifiable, Codable {
  case comment, generic, invisible, keyword, line, literal, name, number, operation, punctuation, string
  var id: Self { self }
  var title: String {
    switch self {
    case .comment: "注释"
    case .generic: "语法指令"
    case .literal: "常量"
    case .name: "名称"
    case .keyword: "关键字"
    case .string: "字符串"
    case .number: "数字"
    case .operation: "运算符"
    case .punctuation: "标点"
    case .invisible: "不可见字符"
    case .line: "行号"
    }
  }

  static func classify(_ token: String) -> Self {
    if token.hasPrefix("//") || token.hasPrefix("/*") || token.hasPrefix("#") { return .comment }
    if ["true", "false", "nil", "null", "undefined", "none"].contains(token.lowercased()) { return .literal }
    if token.first == "@" { return .generic }
    if token.hasPrefix("\"") || token.hasPrefix("'") { return .string }
    if token.first?.isNumber == true { return .number }
    if token.first.map({ "+-*/=<>!&|%".contains($0) }) == true { return .operation }
    if token.first.map({ ".,:;(){}[]".contains($0) }) == true { return .punctuation }
    return .keyword
  }
}

struct EditorTheme: Codable, Equatable, Identifiable {
  var id: String
  var title: String
  var dark: Bool
  var background: UInt32
  var text: UInt32
  var current: UInt32
  var selection: UInt32
  var tokens: [SyntaxCategory: UInt32]
  var disabled: Set<SyntaxCategory> = [.operation, .punctuation, .name, .generic]
  var interface: ThemeInterface?
  var style: ThemeStyle?

  var overrides: ThemeInterface { interface ?? ThemeInterface() }

  /// Filled interface for live workspace display only; does not affect persisted themes.
  func displayResolved() -> EditorTheme {
    var copy = self
    copy.interface = overrides.mergingDerived(from: self)
    return copy
  }

  func tokenRGB(_ category: SyntaxCategory) -> UInt32 {
    if let value = tokens[category] { return value }
    switch category {
    case .literal: return tokens[.number] ?? text
    case .generic: return tokens[.keyword] ?? text
    default: return text
    }
  }

  func color(for category: SyntaxCategory) -> Color? {
    guard !disabled.contains(category) else { return nil }
    return Color(themeRGB: tokenRGB(category))
  }

  static func catalog(_ data: Data, hidden: Set<String> = []) -> [Self] {
    let overrides = (try? JSONDecoder().decode([String: Self].self, from: data)) ?? [:]
    let builtIns = Set(presets.map(\.id))
    let custom = overrides.values.filter { !builtIns.contains($0.id) }
      .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    return (presets.map { overrides[$0.id] ?? $0 } + custom).filter { !hidden.contains($0.id) }
  }

  static let presets = [
    Self.make("paper", "Codefolio 纸白", false, [0xfcf9f5, 0x27231f, 0xf2ece3, 0xeedbb9, 0x756b61, 0x8b37a3, 0x28764e, 0x966016]),
    Self.make("graphite", "Codefolio 石墨", true, [0x17171b, 0xe9e4db, 0x25242a, 0x553f24, 0xaaa29b, 0xc591f5, 0x81c99b, 0xf2bb73]),
    Self.make("harbor", "Harbor", true, [0x142129, 0xe7eff1, 0x213640, 0x325365, 0x9baeb6, 0x88c5ff, 0x98d5bd, 0xffca92]),
    Self.make("orchid", "Orchid", true, [0x241e2c, 0xf2e9fa, 0x322a40, 0x58436a, 0xb9a8c5, 0xe0a6ed, 0xcce3a8, 0xf7bf9c]),
    Self.make("ink", "Ink", false, [0xf8fafc, 0x202b3a, 0xecf0f5, 0xc9ddf5, 0x586674, 0x365d9a, 0x226c52, 0x973b58]),
    Self.make("linen", "Linen", false, [0xfaf6ec, 0x392a20, 0xf0e8d8, 0xead2a6, 0x716350, 0x924a52, 0x44704c, 0x845026]),
    Self.make("forest", "Forest", true, [0x182622, 0xe8f1e4, 0x263832, 0x3b584e, 0xa5b6a7, 0xb6d9aa, 0xcadf92, 0xefc387]),
    Self.make("high", "High Contrast", false, [0xffffff, 0x141414, 0xf2f2f2, 0xbeddff, 0x525252, 0x592f96, 0x08632b, 0x8f2c20]),
  ]

  private static func make(_ id: String, _ title: String, _ dark: Bool, _ rgb: [UInt32]) -> Self {
    Self(id: id, title: title, dark: dark, background: rgb[0], text: rgb[1], current: rgb[2], selection: rgb[3],
         tokens: [.comment: rgb[4], .keyword: rgb[5], .string: rgb[6], .number: rgb[7],
                  .operation: rgb[5], .punctuation: rgb[4], .invisible: rgb[4], .line: rgb[4]])
  }
}

extension ThemeInterface {
  func mergingDerived(from theme: EditorTheme) -> ThemeInterface {
    var merged = self
    for role in ThemeRole.allCases where merged.colors[role.rawValue] == nil {
      if let rgb = ThemeInterface.derivedRGB(role, theme: theme) {
        merged.colors[role.rawValue] = rgb
      }
    }
    return merged
  }

  static func derivedRGB(_ role: ThemeRole, theme: EditorTheme) -> UInt32? {
    let bg = theme.background
    let text = theme.text
    let current = theme.current
    let selection = theme.selection
    let keyword = theme.tokenRGB(.keyword)
    let string = theme.tokenRGB(.string)
    let comment = theme.tokenRGB(.comment)
    let accent = keyword
    let line = ThemeRGB.mix(bg, text, 0.18)
    let raised = theme.dark ? ThemeRGB.lighten(bg, 0.05) : ThemeRGB.darken(bg, 0.03)
    let sunken = theme.dark ? ThemeRGB.darken(bg, 0.04) : ThemeRGB.lighten(bg, 0.02)
    switch role {
    case .background: return bg
    case .foreground, .snippetTitle, .attachmentTitle, .tabTitle, .tabHoverTitle, .tabActiveTitle, .previewText:
      return text
    case .accent, .cursor, .previewLink, .calloutNote: return accent
    case .onAccent: return theme.dark ? bg : 0xfff7e9
    case .selected, .sidebarInactive, .listInactive, .selectedText, .tabHoverBackground, .tabActiveBackground:
      return selection
    case .currentLine, .markdownCodeLine, .previewCode: return current
    case .sectionDivider, .subsectionDivider, .itemDivider, .tabDivider, .toolbarDivider, .previewBorder, .previewQuote:
      return line
    case .sidebarBackground: return theme.dark ? ThemeRGB.mix(bg, 0x000000, 0.12) : ThemeRGB.mix(bg, 0xffffff, 0.35)
    case .listBackground, .tabBackground: return raised
    case .snippetBackground: return bg
    case .previewBackground, .attachmentBackground, .toolbar, .detachedToolbar, .assistantBar:
      return sunken
    case .previewKeyword, .calloutImportant: return keyword
    case .previewString, .calloutTip: return string
    case .previewNumber, .calloutWarning: return theme.tokenRGB(.number)
    case .previewComment: return comment
    case .calloutCaution: return theme.tokenRGB(.number)
    }
  }
}

private enum ThemeRGB {
  static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
    let t = max(0, min(1, t))
    func ch(_ c: UInt32, _ i: Int) -> Double { Double((c >> i) & 255) }
    let r = ch(a, 16) * (1 - t) + ch(b, 16) * t
    let g = ch(a, 8) * (1 - t) + ch(b, 8) * t
    let b = ch(a, 0) * (1 - t) + ch(b, 0) * t
    return UInt32(r.rounded()) << 16 | UInt32(g.rounded()) << 8 | UInt32(b.rounded())
  }

  static func lighten(_ c: UInt32, _ amount: Double) -> UInt32 { mix(c, 0xffffff, amount) }
  static func darken(_ c: UInt32, _ amount: Double) -> UInt32 { mix(c, 0x000000, amount) }
}

extension Color {
  init(themeRGB: UInt32) {
    self.init(red: Double((themeRGB >> 16) & 255) / 255, green: Double((themeRGB >> 8) & 255) / 255,
              blue: Double(themeRGB & 255) / 255)
  }

  var themeRGB: UInt32? {
    guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
    return UInt32((rgb.redComponent * 255).rounded()) << 16
      | UInt32((rgb.greenComponent * 255).rounded()) << 8
      | UInt32((rgb.blueComponent * 255).rounded())
  }
}

