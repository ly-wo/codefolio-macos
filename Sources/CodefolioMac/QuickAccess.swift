import AppKit
import CodefolioData
import SwiftUI

struct QuickAccess: View {
  @ObservedObject var model: LibraryModel
  @ObservedObject var navigation: WorkspaceNavigation
  let openLibrary: () -> Void
  let openSettings: () -> Void
  let closePanel: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @AppStorage("assistantClearSearch") private var clearSearch = false
  @AppStorage("assistantPreviewOnOpen") private var previewOnOpen = false
  @AppStorage("assistantReturnOpens") private var returnOpens = false
  @AppStorage("assistantPrimaryAction") private var primary = ""
  @AppStorage("assistantOptionAction") private var option = QuickAction.open
  @AppStorage("assistantCommandAction") private var command = QuickAction.none
  @AppStorage("assistantCustomFilter") private var customFilter = false
  @AppStorage("assistantDefaultFilter") private var defaultFilter = ""
  @AppStorage("assistantPreviewSize") private var previewSize = QuickPreviewSize.medium
  @AppStorage("languageDetection") private var detection = LanguageDetection.unlessFolder
  @AppStorage("defaultSnippetLanguage") private var defaultLanguage = "Plain text"
  @AppStorage("disabledLanguages") private var disabledLanguages = Data()
  @FocusState private var searchFocused: Bool
  @State private var creating = false
  @State private var query = ""
  @State private var cursor = 0
  @State private var partIndex = 0
  @State private var feedback = ""
  @State private var preview = false
  @AppStorage("folderDefaultLanguages") private var folderLanguageData = Data()
  @State private var draft = Entry()
  @State private var manualLanguage = false

  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface()) }
  private var results: [Entry] {
    let filter = LibrarySearch(customFilter ? defaultFilter : "")
    return Array(model.entries.lazy.filter {
      $0.kind == "snippet" && !$0.deleted && $0.matches(query)
        && filter.score($0, folderNames: $0.folder.flatMap { model.ledger.entries[$0]?.title }.map { [$0] } ?? []) != nil
    }.prefix(20))
  }
  private var choice: Entry? { results.indices.contains(cursor) ? results[cursor] : nil }
  private var part: Fragment? {
    guard let choice, choice.fragments.indices.contains(partIndex) else { return nil }
    return choice.fragments[partIndex]
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      if creating { capture } else { browse }
    }
    .frame(width: 376)
    .background(palette.panel)
    .tint(palette.accent)
    .onAppear {
      searchFocused = !creating
      if clearSearch { query = "" }
      if !creating { preview = previewOnOpen }
    }
    .onChange(of: creating) { searchFocused = !creating }
    .onChange(of: query) { cursor = 0; partIndex = 0; feedback = "" }
    .onChange(of: results.map(\.id)) { cursor = max(0, min(cursor, results.count - 1)); partIndex = 0 }
    .onExitCommand {
      if preview && !creating { preview = false } else { closePanel() }
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      if creating {
        Button { creating = false } label: { Label("查找", systemImage: "chevron.left") }
          .help("返回查找")
        Spacer()
      } else {
        searchField
        Button {
          if draft.title.isEmpty, draft.fragments[0].content.isEmpty {
            draft.fragments[0].language = availableLanguages(disabledLanguages).contains(defaultLanguage)
              ? defaultLanguage : "Plain text"
          }
          creating = true
        } label: { Label("速记", systemImage: "plus") }
          .help("新建速记")
      }
      Menu {
        Button("打开资料库") { launchLibrary(nil) }
        Button("设置…") { closePanel(); openSettings() }
        Button("版本更新…") {
          navigation.settingsPage = "updates"
          closePanel()
          openSettings()
        }
        Divider()
        Button("退出 Codefolio") { NSApp.terminate(nil) }
      } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("快查操作")
    }
    .buttonStyle(.bordered)
    .padding(8)
    .background(palette.color(.assistantBar, fallback: palette.panel))
  }

  private var searchField: some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
      TextField("搜索标题、标签和代码", text: $query)
        .textFieldStyle(.plain).focused($searchFocused)
        .onKeyPress(keys: [.return], phases: .down) { press in
          perform(press.modifiers.contains(.command) ? command : press.modifiers.contains(.option) ? option : primaryAction)
          return .handled
        }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.rightArrow) { if choice != nil { preview = true }; return .handled }
        .onKeyPress(.leftArrow) {
          if preview { preview = false; return .handled }
          return .ignored
        }
    }
    .padding(.horizontal, 8)
    .frame(height: 28)
    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 7))
    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(searchFocused ? palette.accent : palette.line) }
  }

  private var browse: some View {
    VStack(spacing: 0) {
      if results.isEmpty {
        Text(query.isEmpty ? "暂无片段" : "无搜索结果")
          .foregroundStyle(palette.muted).padding(18)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 1) {
              ForEach(Array(results.enumerated()), id: \.element.id) { index, entry in
                Button {
                  cursor = index
                  partIndex = 0
                  searchFocused = true
                  let modifiers = NSEvent.modifierFlags
                  perform(modifiers.contains(.command) ? command : modifiers.contains(.option) ? option : primaryAction)
                } label: {
                  LibraryResultRow(entry: entry)
                    .padding(.horizontal, 4)
                    .background(index == cursor ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).id(index)
              }
            }.padding(.horizontal, 7)
          }
          .frame(height: CGFloat(min(results.count, preview ? 4 : 8) * 44))
          .onChange(of: cursor) { proxy.scrollTo(cursor) }
        }
      }
      if preview, let choice, let part {
        Divider()
        VStack(alignment: .leading, spacing: 7) {
          if choice.fragments.count > 1 {
            Picker("预览子片段", selection: $partIndex) {
              ForEach(Array(choice.fragments.enumerated()), id: \.element.id) { index, fragment in
                Text(fragment.label).tag(index)
              }
            }.controlSize(.small)
          } else {
            Text(part.language).font(.caption.weight(.medium)).foregroundStyle(palette.muted)
          }
          Text(part.content.isEmpty ? "空片段" : part.content)
            .font(.system(.caption, design: .monospaced)).lineLimit(previewSize.lines)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.padding(10).background(palette.canvas)
      }
      Divider()
      HStack {
        Text(feedback.isEmpty ? "↑ ↓ 选择 · ↩ " + primaryAction.rawValue : feedback)
          .font(.caption2).foregroundStyle(palette.muted).lineLimit(1)
          .accessibilityAddTraits(.updatesFrequently)
        Spacer()
        Button { preview.toggle() } label: { Image(systemName: "eye") }
          .help("预览").accessibilityLabel("预览").disabled(choice == nil)
        Button { launchLibrary(choice?.id) } label: { Image(systemName: "macwindow") }
          .help("打开资料库").accessibilityLabel("打开资料库")
        Button(action: copy) {
          Text("复制").foregroundStyle(palette.onAccent)
        }.buttonStyle(.borderedProminent).disabled(part == nil)
      }.controlSize(.small).padding(9)
    }
  }

  private var capture: some View {
    VStack(alignment: .leading, spacing: 9) {
      TextField("片段标题", text: $draft.title)
      HStack {
        Picker("语言", selection: Binding(get: { draft.fragments[0].language }, set: { value in
          manualLanguage = true
          draft.fragments[0].language = value
        })) {
          ForEach(availableLanguages(disabledLanguages, including: draft.fragments[0].language), id: \.self) {
            Text($0).tag($0)
          }
        }
        Picker("文件夹", selection: $draft.folder) {
          Text("未分类").tag(String?.none)
          ForEach(model.collections.filter { $0.kind == "folder" }) { Text($0.title).tag(Optional($0.id)) }
        }
      }.controlSize(.small)
      TextEditor(text: $draft.fragments[0].content)
        .font(.system(.callout, design: .monospaced))
        .accessibilityLabel("片段内容")
        .scrollContentBackground(.hidden).padding(6)
        .frame(height: 115).background(palette.canvas, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(palette.line) }
      HStack {
        Text(feedback).foregroundStyle(palette.muted).font(.caption2)
        Spacer()
        Button("取消") { creating = false }
        Button("保存片段") {
          if !manualLanguage {
            let folders = (try? JSONDecoder().decode([String: String].self, from: folderLanguageData)) ?? [:]
            let preferred = draft.folder.flatMap { folders[$0] }
            draft.fragments[0].language = detection.resolve(draft.fragments[0].content, folder: preferred,
              fallback: defaultLanguage, available: availableLanguages(disabledLanguages))
          }
          if model.save(draft) {
            feedback = "片段已保存"
            query = ""
            draft = Entry()
            manualLanguage = false
            creating = false
          } else { feedback = model.error ?? "片段保存失败" }
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.padding(11)
  }

  private var primaryAction: QuickAction { QuickAction.primary(primary, legacyOpens: returnOpens) }

  private func perform(_ action: QuickAction) {
    switch action {
    case .copy: copy()
    case .open: if let choice { launchLibrary(choice.id) }
    case .preview: if choice != nil { preview.toggle() }
    case .none: break
    }
  }

  private func move(_ amount: Int) {
    cursor = max(0, min(results.count - 1, cursor + amount))
    partIndex = 0
    feedback = ""
  }

  private func copy() {
    guard let part else { return }
    NSPasteboard.general.clearContents()
    if NSPasteboard.general.setString(part.content, forType: .string) { feedback = "已复制当前子片段" }
  }

  private func launchLibrary(_ id: String?) {
    if let id { navigation.entryID = id }
    closePanel()
    openLibrary()
  }
}
