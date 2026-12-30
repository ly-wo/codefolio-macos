import AppKit
import SwiftUI

enum ThemeRole: String, CaseIterable, Identifiable {
  case background, foreground, accent, onAccent, selected, sectionDivider, subsectionDivider, itemDivider
  case sidebarBackground, sidebarInactive, listBackground, listInactive, assistantBar
  case snippetTitle, cursor, currentLine, snippetBackground, selectedText, markdownCodeLine
  case attachmentTitle, attachmentBackground
  case tabTitle, tabBackground, tabHoverTitle, tabHoverBackground, tabActiveTitle, tabActiveBackground, tabDivider
  case toolbar, detachedToolbar, toolbarDivider
  case previewBackground, previewText, previewLink, previewBorder, previewCode, previewKeyword, previewString,
       previewNumber, previewComment, previewQuote
  case calloutNote, calloutTip, calloutImportant, calloutWarning, calloutCaution

  var id: Self { self }

  var title: String {
    switch self {
    case .background: "背景"
    case .foreground: "前景"
    case .accent: "强调色"
    case .onAccent: "强调色上的文字"
    case .selected: "选中内容背景"
    case .sectionDivider: "分区分隔线"
    case .subsectionDivider: "子分区分隔线"
    case .itemDivider: "项目分隔线"
    case .sidebarBackground: "边栏背景"
    case .sidebarInactive: "边栏选中项（窗口非活跃时）"
    case .listBackground: "片段列表背景"
    case .listInactive: "片段列表选中项（窗口非活跃时）"
    case .assistantBar: "助手工具栏背景"
    case .snippetTitle: "片段标题"
    case .cursor: "光标"
    case .currentLine: "当前行"
    case .snippetBackground: "源码区背景"
    case .selectedText: "选中文本背景"
    case .markdownCodeLine: "Markdown 代码围栏区域"
    case .attachmentTitle: "附件标题"
    case .attachmentBackground: "附件背景"
    case .tabTitle: "标签页标题"
    case .tabBackground: "标签页背景"
    case .tabHoverTitle: "标签页标题（悬停）"
    case .tabHoverBackground: "标签页背景（悬停）"
    case .tabActiveTitle: "选中标签页标题"
    case .tabActiveBackground: "选中标签页背景"
    case .tabDivider: "标签页分隔线"
    case .toolbar: "工具栏背景"
    case .detachedToolbar: "独立片段窗口的工具栏背景"
    case .toolbarDivider: "工具栏分隔线"
    case .previewBackground: "预览背景"
    case .previewText: "预览正文"
    case .previewLink: "预览链接"
    case .previewBorder: "预览边框"
    case .previewCode: "代码块背景"
    case .previewKeyword: "代码关键字"
    case .previewString: "代码字符串"
    case .previewNumber: "代码数字"
    case .previewComment: "代码注释"
    case .previewQuote: "引用分隔线"
    case .calloutNote: "提醒 · 备注"
    case .calloutTip: "提醒 · 提示"
    case .calloutImportant: "提醒 · 重要"
    case .calloutWarning: "提醒 · 警告"
    case .calloutCaution: "提醒 · 注意"
    }
  }

  var description: String {
    switch self {
    case .markdownCodeLine: "应用于 Markdown 源码中成对的代码围栏及其内部行。"
    case .sidebarInactive, .listInactive: "仅当应用窗口不是当前键盘操作目标时显示。"
    case .detachedToolbar: "从片段列表选择在新窗口中打开时使用。"
    case .tabHoverTitle, .tabHoverBackground: "将指针移到未选中的子片段标签页即可看到效果。"
    case .calloutNote, .calloutTip, .calloutImportant, .calloutWarning, .calloutCaution:
      "应用于 Markdown 中相应的引用提醒语法。"
    default: "启用后将此颜色应用到「\(title)」。关闭后使用主题的默认颜色。"
    }
  }
}

enum ThemeOption: String, CaseIterable, Identifiable {
  case accentIcons, translucentSidebar, wallpaper
  var id: Self { self }
  var title: String {
    switch self {
    case .accentIcons: "使用边栏图标强调色"
    case .translucentSidebar: "使用半透明边栏"
    case .wallpaper: "允许窗口随桌面色调调整"
    }
  }
  var detail: String {
    switch self {
    case .accentIcons: "资料库和文件夹图标采用当前主题的强调色。自定义标签颜色依然优先。"
    case .translucentSidebar: "通过 macOS 材质呈现边栏背景。"
    case .wallpaper: "使用随桌面变化的系统窗口材质。开启减少透明度时使用实色。"
    }
  }
}

struct ThemeInterface: Codable, Equatable, Sendable {
  var colors: [String: UInt32] = [:]
  var options: [String: Bool] = [:]
  var inactiveColors: [String: UInt32]?

  func color(_ role: ThemeRole, fallback: Color) -> Color {
    colors[role.rawValue].map { Color(themeRGB: $0) } ?? fallback
  }

  func option(_ role: ThemeOption, fallback: Bool) -> Bool { options[role.rawValue] ?? fallback }

  mutating func setEnabled(_ enabled: Bool, for role: ThemeRole, initial: UInt32) {
    let key = role.rawValue
    if enabled { colors[key] = inactiveColors?[key] ?? initial }
    else if let removed = colors.removeValue(forKey: key) {
      var remembered = inactiveColors ?? [:]
      remembered[key] = removed
      inactiveColors = remembered
    }
  }
}

enum ThemeStyle: String, CaseIterable, Identifiable, Codable {
  case automatic = "自动", light = "浅色", dark = "深色"
  var id: Self { self }
}

enum ThemeMode: String, CaseIterable, Identifiable {
  case system = "使用系统设置", single = "单个主题"
  var id: Self { self }
}

struct StoredWorkspaceTheme: DynamicProperty {
  @AppStorage("editorThemes") var data = Data()
  @AppStorage("editorRemovedThemes") var removed = Data()
  @AppStorage("editorLightTheme") var light = "paper"
  @AppStorage("editorDarkTheme") var dark = "graphite"
  @AppStorage("editorSingleTheme") var single = "paper"
  @AppStorage("editorThemeMode") var mode = ThemeMode.system
  @AppStorage("appearance") var legacy = "system"

  var hidden: Set<String> { (try? JSONDecoder().decode(Set<String>.self, from: removed)) ?? [] }
  var themes: [EditorTheme] { EditorTheme.catalog(data, hidden: hidden) }

  func active(for scheme: ColorScheme) -> EditorTheme {
    let id = mode == .single ? single : scheme == .dark ? dark : light
    return themes.first { $0.id == id } ?? EditorTheme.presets[scheme == .dark ? 1 : 0]
  }

  var forcedScheme: ColorScheme? {
    if mode == .single {
      let theme = active(for: .light)
      switch theme.style ?? .automatic {
      case .automatic: return theme.dark ? .dark : .light
      case .light: return .light
      case .dark: return .dark
      }
    }
    return legacy == "dark" ? .dark : legacy == "light" ? .light : nil
  }
}

extension EnvironmentValues {
  @Entry var editorTheme: EditorTheme? = nil
  /// User-defined interface colors before `displayResolved()` derivation (for explicit override detection).
  @Entry var workspaceThemeOverrides: ThemeInterface = ThemeInterface()
}

struct ApplyWorkspaceTheme: ViewModifier {
  @ObservedObject private var preview = WorkspaceThemePreview.shared
  private var store = StoredWorkspaceTheme()

  func body(content: Content) -> some View {
    let forced = forcedColorScheme()
    let effectiveScheme = forced ?? preview.systemScheme
    let active = preview.engaged?.draft ?? store.active(for: effectiveScheme)
    content
      .environment(\.editorTheme, active.displayResolved())
      .environment(\.workspaceThemeOverrides, active.overrides)
      .environment(\.colorScheme, effectiveScheme)
      .preferredColorScheme(effectiveScheme)
  }

  private func forcedColorScheme() -> ColorScheme? {
    if let engaged = preview.engaged { return engaged.forcedScheme() }
    return store.forcedScheme
  }
}

struct WorkspaceBackdrop: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView(frame: .zero)
    view.material = .underWindowBackground
    view.blendingMode = .behindWindow
    view.state = .followsWindowActiveState
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

extension Color {
  static func contrastingText(on rgb: UInt32) -> Color {
    // Compare black and white contrast against the actual override, independent of system appearance.
    func linear(_ shift: Int) -> Double {
      let value = Double((rgb >> shift) & 255) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    let luminance = 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    return luminance > 0.179 ? .black : .white
  }
}
