import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MarkdownStyle: Codable, Identifiable, Equatable {
  var id: String = UUID().uuidString
  var name: String
  var css: String

  static let presets: [Self] = [
    Self(id: "modern", name: "Modern", css: "body { font: 14px/1.55 system-ui; }"),
    Self(id: "compact", name: "Compact", css: "body { padding: 12px; font: 12px/1.4 system-ui; }\np { margin: .4em 0; }"),
    Self(id: "git", name: "仓库文档", css: """
      /* Repository documentation */
      :root {
        --document-width: 54rem;
        --panel: color-mix(in srgb, CanvasText 7%, Canvas);
        --heading-gap: 0.35em;
      }

      body {
        max-width: var(--document-width);
        margin: 0 auto;
        font: 14px/1.6 system-ui, sans-serif;
      }

      h1, h2 { padding-bottom: var(--heading-gap); }
      pre { background: var(--panel); tab-size: 4; }
      blockquote { padding-inline-start: 1em; }

      @media (prefers-color-scheme: dark) {
        :root { --panel: color-mix(in srgb, CanvasText 12%, Canvas); }
      }
      """),
    Self(id: "mono", name: "Mono", css: "body { font: 13px/1.65 ui-monospace, monospace; }\nh1, h2, h3 { letter-spacing: -.04em; }"),
    Self(id: "news", name: "Newsprint", css: "body { font: 16px/1.6 Georgia, serif; }\nh1 { letter-spacing: -.03em; }\nblockquote { font-style: italic; }"),
    Self(id: "paper", name: "Paper", css: "body { font: 15px/1.7 Charter, Georgia, serif; max-width: 46em; margin: auto; }\npre { border: 1px solid var(--rule); }"),
    Self(id: "vector", name: "Vector", css: "body { font: 14px/1.55 system-ui; }\nh1, h2, h3 { color: var(--accent); }\npre { border-inline-start: 3px solid var(--accent); }")
  ]

  static func catalog(_ data: Data) -> [Self] {
    let updated = (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    let byID = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let builtInIDs = Set(presets.map(\.id))
    return presets.map { byID[$0.id] ?? $0 } + updated.filter { !builtInIDs.contains($0.id) }
  }
}

struct MarkdownPreferences: View {
  @AppStorage("markdownRememberMode") private var remember = false
  @AppStorage("editorMarkdownHeadings") private var headings = true
  @AppStorage("markdownDefaultPreview") private var defaultPreview = ReaderMode.source.rawValue
  @AppStorage("markdownCompleteLists") private var completeLists = true
  @AppStorage("markdownSpellcheck") private var spellcheck = false
  @AppStorage("markdownKeepBreaks") private var keepBreaks = false
  @AppStorage("markdownSmartPunctuation") private var smartPunctuation = true
  @AppStorage("markdownGuessCode") private var guessCode = false
  @AppStorage("markdownCopyButton") private var copyButton = true
  @AppStorage("markdownWrapCode") private var wrapCode = true
  @AppStorage("markdownHeadingDividers") private var dividers = true
  @AppStorage("markdownStyles") private var stored = Data()
  @AppStorage("markdownActiveStyle") private var active = ""
  @AppStorage("markdownCompactPreview") private var compact = false
  @State private var themes = false
  @State private var editing = MarkdownStyle.presets[0]
  @State private var showPreview = false
  @State private var importing = false
  @State private var exporting = false
  @State private var export = ExportFile()
  @State private var failure: String?
  private let cssType = UTType(filenameExtension: "css") ?? .plainText
  @Environment(\.colorScheme) private var scheme
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme) }
  private var list: [MarkdownStyle] { MarkdownStyle.catalog(stored) }
  private var selected: MarkdownStyle? { list.first { $0.id == editing.id } }
  private var builtIn: MarkdownStyle? { MarkdownStyle.presets.first { $0.id == editing.id } }
  private var isDirty: Bool { editing != selected }
  private var activeID: String { active.isEmpty ? compact ? "compact" : "modern" : active }

  var body: some View {
    VStack(spacing: 12) {
      Picker("Markdown 设置", selection: $themes) {
        Text("选项").tag(false)
        Text("主题").tag(true)
      }.labelsHidden().pickerStyle(.segmented).frame(width: 156)
      if themes { themePanel } else { options }
    }
    .onAppear { editing = list.first { $0.id == activeID } ?? MarkdownStyle.presets[0] }
    .fileImporter(isPresented: $importing, allowedContentTypes: [cssType]) { result in
      do {
        let file = try result.get()
        let data = try readScoped(file, maximum: 100_000)
        guard let css = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        addStyle(named: file.deletingPathExtension().lastPathComponent, css: css)
      } catch { failure = error.localizedDescription }
    }
    .fileExporter(isPresented: $exporting, document: export, contentType: cssType,
                  defaultFilename: "Codefolio-Markdown") { result in
      if case let .failure(error) = result { failure = error.localizedDescription }
    }
    .alert("Markdown 主题", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("好") { failure = nil }
    } message: { Text(failure ?? "") }
  }

  private var options: some View {
    VStack(alignment: .leading, spacing: 14) {
      PreferenceRow("预览模式") {
        VStack(alignment: .leading, spacing: 6) {
          Toggle("记住每个片段所选的预览模式", isOn: $remember)
          Picker("默认模式", selection: $defaultPreview) {
            ForEach(ReaderMode.allCases) { Text($0.rawValue).tag($0.rawValue) }
          }.frame(width: 208)
        }
      }
      PreferenceRow("编辑") {
        VStack(alignment: .leading, spacing: 5) {
          Toggle("在源码中突出标题层级", isOn: $headings)
          Toggle("自动补全代码围栏和列表", isOn: $completeLists)
          Toggle("自动检查拼写和语法", isOn: $spellcheck)
        }
      }
      PreferenceRow("预览") {
        VStack(alignment: .leading, spacing: 5) {
          Toggle("保留段落中的单次换行", isOn: $keepBreaks)
          Toggle("智能标点（省略号、破折号和版权符号）", isOn: $smartPunctuation)
          Toggle("尝试为未声明语言的代码块高亮", isOn: $guessCode)
          Toggle("在代码块上显示复制按钮", isOn: $copyButton)
          Toggle("代码块自动换行", isOn: $wrapCode)
          Toggle("显示标题分隔线", isOn: $dividers)
        }
      }
    }.padding(.vertical, 8)
  }

  private var themePanel: some View {
    VStack(spacing: 10) {
      HStack(alignment: .top, spacing: 12) {
        VStack(spacing: 0) {
          ScrollView {
            VStack(spacing: 1) {
              ForEach(list) { style in
                Button { editing = style } label: {
                  HStack(spacing: 6) {
                    Text(style.name).lineLimit(1)
                    Spacer()
                    if style.id == activeID { Image(systemName: "checkmark").foregroundStyle(palette.accent) }
                  }.padding(.horizontal, 9).frame(height: 25)
                    .background(style.id == editing.id ? palette.selection : .clear)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                  .disabled(isDirty && editing.id != style.id)
                  .accessibilityAddTraits(style.id == editing.id ? .isSelected : [])
              }
            }
          }.frame(height: 246)
          Divider()
          HStack {
            Button {
              addStyle(named: "自定主题", css: editing.css)
            } label: { Image(systemName: "plus") }.accessibilityLabel("添加 Markdown 主题")
              .disabled(isDirty)
            Button {
              let updated = list.filter { $0.id != editing.id }
              if let data = try? JSONEncoder().encode(updated) { stored = data }
              if active == editing.id { active = "modern" }
              editing = list.first { $0.id == activeID } ?? MarkdownStyle.presets[0]
            } label: { Image(systemName: "minus") }.accessibilityLabel("移除 Markdown 主题")
              .disabled(builtIn != nil || isDirty)
            Spacer()
            Menu {
              Button("复制主题") { addStyle(named: editing.name + " 副本", css: editing.css) }
              Button("导入 CSS…") { importing = true }.disabled(isDirty)
              Button("导出 CSS…") {
                export = ExportFile(Data(editing.css.utf8))
                exporting = true
              }
            } label: {
              Label("管理 Markdown 主题", systemImage: "gearshape").labelStyle(.iconOnly)
            }.fixedSize().accessibilityLabel("管理 Markdown 主题")
          }.buttonStyle(.borderless).padding(.horizontal, 6).frame(height: 28)
        }.frame(width: 150)
          .background(palette.panel, in: RoundedRectangle(cornerRadius: 6))
        VStack(spacing: 7) {
          if builtIn == nil { TextField("主题名称", text: $editing.name) }
          CSSThemeSource(text: $editing.css, palette: palette)
            .id(editing.id)
            .clipShape(.rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(palette.line).allowsHitTesting(false) }
        }.frame(height: 273)
      }
      HStack {
        Button("预览…") { showPreview.toggle() }.popover(isPresented: $showPreview) {
          MarkdownPreview(text: "# Markdown 主题\n\n**片段预览**和 [链接](https://example.org)。\n\n> 引用示例\n\n    let version = 2", cssOverride: editing.css)
            .frame(width: 425, height: 282)
        }
        Spacer()
        Button("恢复预设") { if let builtIn { editing = builtIn } }.disabled(builtIn == nil)
        Button("放弃") { if let selected { editing = selected } }.disabled(!isDirty)
        Button("应用") {
          save(editing)
          active = editing.id
        }.buttonStyle(.borderedProminent)
          .disabled((!isDirty && editing.id == activeID) || editing.name.trimmingCharacters(in: .whitespaces).isEmpty
                    || editing.css.utf8.count > 100_000)
      }
    }
  }

  private func addStyle(named name: String, css: String) {
    let existing = Set(list.map(\.name))
    let base = name.isEmpty ? "自定主题" : String(name.prefix(78))
    var name = base
    var index = 2
    while existing.contains(name) {
      name = base + " " + String(index)
      index += 1
    }
    let style = MarkdownStyle(name: name, css: css)
    save(style)
    editing = style
  }

  private func save(_ theme: MarkdownStyle) {
    let updated = list.filter { $0.id != theme.id } + [theme]
    if let data = try? JSONEncoder().encode(updated) { stored = data }
  }
}


private struct CSSThemeSource: View {
  @Binding var text: String
  let palette: WorkspacePalette
  @Environment(\.editorTheme) private var theme

  var body: some View {
    let colors = theme ?? EditorTheme.presets[palette.scheme == .dark ? 1 : 0]
    FragmentSourceEditor(content: text, pending: nil, language: "CSS", palette: palette, mode: .source,
      setMode: nil, preferences: EditorPreferences(
        lineNumbers: false, highlightLine: false, lineEndings: true, styledHeadings: false, fontSize: 12,
        lineHeight: 1.28, tabWidth: 2, indentSpaces: true, autoIndent: true, invisible: true, detectLinks: false,
        fontFamily: "", wrap: true, wrapIndent: 2, completePairs: true, trimTrailing: false, formatPaste: false,
        overscroll: .none, markdownLists: false, markdownSpellcheck: false, theme: colors
      ), change: { value in text = value }, save: { _, _ in true }, accessibilityTitle: "Markdown CSS 源码",
      liveBinding: true)
  }
}
