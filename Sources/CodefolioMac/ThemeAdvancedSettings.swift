import SwiftUI

struct ThemeAdvancedSettings: View {
  let theme: EditorTheme
  let defaultIcons: Bool
  let defaultTranslucent: Bool
  let save: (EditorTheme) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @State private var tab = Page.general
  @State private var draft: EditorTheme
  @State private var information = ""
  private var palette: WorkspacePalette {
    WorkspacePalette(scheme: scheme, interface: draft.displayResolved().overrides)
  }

  init(theme: EditorTheme, defaultIcons: Bool, defaultTranslucent: Bool, save: @escaping (EditorTheme) -> Void) {
    self.theme = theme
    self.defaultIcons = defaultIcons
    self.defaultTranslucent = defaultTranslucent
    self.save = save
    _draft = State(initialValue: theme)
  }

  var body: some View {
    VStack(spacing: 13) {
      Picker("高级主题分类", selection: $tab) {
        ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden().frame(width: 347)
      VStack(spacing: 0) {
        ThemeTableHeader(title: tab == .options ? "界面选项" : "界面元素", colorColumn: tab != .options)
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            if tab == .options {
              ForEach(ThemeOption.allCases, content: optionRow)
            } else {
              ForEach(tab.groups) { group in
                if let title = group.title {
                  Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 3)
                }
                ForEach(group.roles, content: colorRow)
              }
            }
          }
        }.frame(height: 249).id(tab)
        Divider()
        Label(information.isEmpty ? "选择一个项目查看说明。" : information, systemImage: "info.circle")
          .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
          .lineLimit(2).frame(height: 28).padding(.horizontal, 9)
      }.background(palette.canvas)
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(palette.line).allowsHitTesting(false) }
        .clipShape(.rect(cornerRadius: 7))
      HStack {
        Picker("主题风格", selection: Binding(get: { draft.style ?? .automatic }, set: { draft.style = $0 })) {
          ForEach(ThemeStyle.allCases) { Text($0.rawValue).tag($0) }
        }.frame(width: 189)
          .help("单个主题模式下决定界面的浅色或深色外观。")
        Spacer()
        Button("放弃更改") { draft = theme }.disabled(draft == theme)
        Button("完成") { save(draft); dismiss() }.buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(19)
    .frame(width: 586)
    .background(palette.panel)
    .onChange(of: tab) { information = "" }
  }

  private func colorRow(_ role: ThemeRole) -> some View {
    let isEnabled = draft.overrides.colors[role.rawValue] != nil
    return HStack(spacing: 0) {
      Button {
        information = role.description
      } label: {
        Text(role.title).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(.plain)
      Toggle("使用\(role.title)自定义颜色", isOn: Binding(get: { isEnabled }, set: { enabled in
        update { $0.setEnabled(enabled, for: role, initial: suggested(role)) }
        information = role.description
      })).labelsHidden().frame(width: ThemeTableHeader.toggleWidth)
      ColorPicker(role.title + "颜色", selection: Binding(
        get: { Color(themeRGB: draft.overrides.colors[role.rawValue] ?? draft.overrides.inactiveColors?[role.rawValue] ?? suggested(role)) },
        set: { if let rgb = $0.themeRGB { update { $0.colors[role.rawValue] = rgb } } }
      ), supportsOpacity: false).labelsHidden().disabled(!isEnabled).frame(width: ThemeTableHeader.colorWidth)
    }.padding(.horizontal, 10).frame(height: 23)
  }

  private func optionRow(_ option: ThemeOption) -> some View {
    let fallback = option == .accentIcons ? defaultIcons : option == .translucentSidebar ? defaultTranslucent : false
    return HStack(spacing: 0) {
      Button { information = option.detail } label: {
        Text(option.title).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(.plain)
      Toggle(option.title, isOn: Binding(get: { draft.overrides.option(option, fallback: fallback) }, set: { value in
        update { $0.options[option.rawValue] = value }
        information = option.detail
      })).labelsHidden().frame(width: ThemeTableHeader.toggleWidth)
    }.padding(.horizontal, 10).frame(height: 25)
  }

  private func update(_ change: (inout ThemeInterface) -> Void) {
    var value = draft.overrides
    change(&value)
    draft.interface = value
  }

  private func suggested(_ role: ThemeRole) -> UInt32 {
    switch role {
    case .foreground, .snippetTitle, .attachmentTitle, .tabTitle, .tabHoverTitle, .tabActiveTitle, .previewText:
      draft.text
    case .onAccent: palette.onAccent.themeRGB ?? draft.text
    case .accent, .cursor, .previewLink, .calloutNote: palette.accent.themeRGB ?? draft.tokenRGB(.keyword)
    case .selected, .sidebarInactive, .listInactive, .selectedText, .tabHoverBackground, .tabActiveBackground:
      draft.selection
    case .currentLine, .markdownCodeLine, .previewCode: draft.current
    case .sectionDivider, .subsectionDivider, .itemDivider, .tabDivider, .toolbarDivider, .previewBorder, .previewQuote:
      palette.line.themeRGB ?? draft.current
    case .previewKeyword, .calloutImportant: draft.tokenRGB(.keyword)
    case .previewString, .calloutTip: draft.tokenRGB(.string)
    case .previewNumber, .calloutWarning: draft.tokenRGB(.number)
    case .previewComment: draft.tokenRGB(.comment)
    case .calloutCaution: palette.warning.themeRGB ?? draft.tokenRGB(.number)
    default: draft.background
    }
  }

  private enum Page: String, CaseIterable {
    case general = "通用", library = "主窗口", editor = "编辑器", preview = "预览", options = "选项"

    struct Group: Identifiable {
      let title: String?
      let roles: [ThemeRole]
      var id: ThemeRole { roles[0] }
      init(_ roles: [ThemeRole], title: String? = nil) { self.title = title; self.roles = roles }
    }

    var groups: [Group] {
      switch self {
      case .general:
        [Group([.background, .foreground, .accent, .onAccent, .selected, .sectionDivider, .subsectionDivider, .itemDivider])]
      case .library:
        [Group([.sidebarBackground, .sidebarInactive], title: "边栏"),
         Group([.listBackground, .listInactive], title: "片段列表"),
         Group([.assistantBar], title: "助手")]
      case .editor:
        [Group([.snippetTitle, .cursor, .currentLine, .snippetBackground, .selectedText, .markdownCodeLine]),
         Group([.attachmentTitle, .attachmentBackground], title: "附件"),
         Group([.tabTitle, .tabBackground, .tabHoverTitle, .tabHoverBackground, .tabActiveTitle,
                .tabActiveBackground, .tabDivider], title: "标签页"),
         Group([.toolbar, .detachedToolbar, .toolbarDivider], title: "工具栏")]
      case .preview:
        [Group([.previewBackground, .previewText, .previewLink, .previewBorder, .previewCode, .previewKeyword,
                .previewString, .previewNumber, .previewComment, .previewQuote], title: "调色板"),
         Group([.calloutNote, .calloutTip, .calloutImportant, .calloutWarning, .calloutCaution], title: "提醒")]
      case .options: []
      }
    }
  }
}
