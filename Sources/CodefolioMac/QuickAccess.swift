import AppKit
import CodefolioData
import SwiftUI

struct QuickAccess: View {
  @ObservedObject var model: LibraryModel
  @ObservedObject var navigation: WorkspaceNavigation
  let openLibrary: () -> Void
  let openSettings: () -> Void
  let closePanel: () -> Void
  var menuBarCaptureHeight: CGFloat?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @Bindable var search: AssistantSearch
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
  private var query: String { search.query }
  @State private var cursor = 0
  @State private var partIndex = 0
  @State private var feedback = ""
  @State private var preview = false
  @AppStorage("folderDefaultLanguages") private var folderLanguageData = Data()
  @State private var draft = Entry()
  @State private var manualLanguage = false
  @State private var captureError: String?
  @State private var exportingBackup = false

  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface()) }
  private var results: [Entry] {
    creating ? [] : model.listing.quickResults(for: query, filter: customFilter ? defaultFilter : "")
  }
  private var choice: Entry? { results.indices.contains(cursor) ? results[cursor] : nil }
  private var part: Fragment? {
    guard let choice, choice.fragments.indices.contains(partIndex) else { return nil }
    return choice.fragments[partIndex]
  }

  var body: some View {
    let visibleResults = results
    return VStack(spacing: 0) {
      if let height = menuBarCaptureHeight {
        menuBarNavigation
        Divider()
        if creating {
          MenuBarCapture(draft: $draft, language: captureLanguage, folders: model.collections.filter { $0.kind == "folder" },
                         entries: model.entries, languages: captureLanguages, error: captureError, add: saveCapture) {
            optionsMenu
          }
          .frame(height: max(160, height - 41))
        } else {
          searchField.padding(8)
          browse(visibleResults)
        }
      } else {
        header
        if creating { capture } else { browse(visibleResults) }
      }
    }
    .frame(width: menuBarCaptureHeight == nil ? 376 : 350)
    .background(menuBarCaptureHeight == nil ? palette.panel : menuBarSurface)
    .background {
      if menuBarCaptureHeight != nil {
        MenuBarKeyCommands(browse: { creating = false }, create: beginCapture, add: creating ? saveCapture : nil)
      }
    }
    .tint(palette.accent)
    .onAppear {
      searchFocused = !creating
      if !creating { preview = previewOnOpen }
    }
    .onChange(of: creating) { searchFocused = !creating }
    .onChange(of: draft.folder) {
      if !manualLanguage { draft.fragments[0].language = resolvedLanguage(for: draft) }
    }
    .onChange(of: query) { cursor = 0; partIndex = 0; feedback = "" }
    .onChange(of: visibleResults.map(\.id)) { _, ids in cursor = max(0, min(cursor, ids.count - 1)); partIndex = 0 }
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
        Button(action: beginCapture) { Label("速记", systemImage: "plus") }
          .help("新建速记")
      }
      optionsMenu
    }
    .buttonStyle(.bordered)
    .padding(8)
    .background(palette.color(.assistantBar, fallback: palette.panel))
  }

  private var menuBarSurface: Color {
    palette.color(.assistantBar, fallback: MenuBarCaptureColors.surface(scheme))
  }

  private var menuBarNavigation: some View {
    HStack(spacing: 3) {
      modeButton("浏览", symbol: "list.bullet.rectangle.portrait", create: false, key: "1")
      modeButton("创建", symbol: "square.and.pencil", create: true, key: "2")
      Spacer()
      Button { launchLibrary(nil) } label: {
        Image(systemName: "house.fill").frame(width: 30, height: 28).contentShape(Rectangle())
      }.help("打开资料库").accessibilityLabel("打开资料库")
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 8)
    .frame(height: 40)
    .background(menuBarSurface)
  }

  private func modeButton(_ title: String, symbol: String, create: Bool, key: KeyEquivalent) -> some View {
    Button {
      if create { beginCapture() } else { creating = false }
    } label: {
      HStack(spacing: 4) {
        Image(systemName: symbol)
        Text(title)
        Text(create ? "(⇧⌘2)" : "(⇧⌘1)").font(.system(size: 10, weight: .medium))
      }
      .font(.system(size: 12, weight: .semibold))
      .padding(.horizontal, 7).frame(height: 24)
      .background(creating == create ? Color.primary.opacity(0.09) : .clear, in: .rect(cornerRadius: 5))
      .contentShape(Rectangle())
    }
    .keyboardShortcut(key, modifiers: [.command, .shift])
    .accessibilityLabel(title)
    .accessibilityAddTraits(creating == create ? .isSelected : [])
  }

  private var optionsMenu: some View {
    Menu {
      Button("打开资料库") { launchLibrary(nil) }
      Divider()
      Button("导入…", action: importBackup)
      Button("导出…", action: exportBackup).disabled(exportingBackup)
      Divider()
      Button("设置…") { closePanel(); openSettings() }
      Button("版本更新…") {
        navigation.settingsPage = "updates"
        closePanel()
        openSettings()
      }
      Divider()
      Button("退出 Codefolio") { NSApp.terminate(nil) }
    } label: {
      if menuBarCaptureHeight != nil {
        HStack(spacing: 3) {
          Image(systemName: "gearshape.fill")
          Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
        }.frame(height: 24)
      } else { Image(systemName: "ellipsis.circle") }
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .accessibilityLabel("快查操作")
  }

  private var searchField: some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
      TextField("搜索标题、标签和代码", text: $search.query)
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

  private func browse(_ results: [Entry]) -> some View {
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
                .buttonStyle(.plain).id(entry.id)
              }
            }.padding(.horizontal, 7)
          }
          .frame(height: CGFloat(min(results.count, preview ? 4 : 8) * 44))
          .onChange(of: cursor) {
            if results.indices.contains(cursor) { proxy.scrollTo(results[cursor].id) }
          }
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
        if menuBarCaptureHeight != nil { optionsMenu }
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
        Picker("语言", selection: captureLanguage) {
          ForEach(captureLanguages, id: \.self) {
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
        Text(captureError ?? "").foregroundStyle(palette.muted).font(.caption2)
        Spacer()
        Button("取消") { creating = false }
        Button("保存片段", action: saveCapture)
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.padding(11)
  }

  private var captureLanguages: [String] {
    availableLanguages(disabledLanguages, including: draft.fragments[0].language)
  }

  private var captureLanguage: Binding<String> {
    Binding(get: { draft.fragments[0].language }, set: {
      manualLanguage = true
      draft.fragments[0].language = $0
    })
  }

  private func beginCapture() {
    guard !creating else { return }
    if !manualLanguage, draft.fragments[0].content.isEmpty {
      draft.fragments[0].language = resolvedLanguage(for: draft)
    }
    creating = true
  }

  private func resolvedLanguage(for entry: Entry) -> String {
    let folders = (try? JSONDecoder().decode([String: String].self, from: folderLanguageData)) ?? [:]
    return detection.resolve(entry.fragments[0].content, folder: entry.folder.flatMap { folders[$0] },
                             fallback: defaultLanguage, available: availableLanguages(disabledLanguages))
  }

  private func saveCapture() {
    var entry = draft
    if entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      guard !entry.fragments[0].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
      entry.title = "未命名 Snippet"
    }
    if !manualLanguage { entry.fragments[0].language = resolvedLanguage(for: entry) }
    guard model.save(entry) else {
      captureError = model.error ?? "片段保存失败"
      return
    }
    search.query = ""
    feedback = "片段已保存"
    captureError = nil
    draft = Entry()
    manualLanguage = false
    creating = false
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

  private func importBackup() {
    closePanel()
    Task { @MainActor in
      NSApp.activate(ignoringOtherApps: true)
      BackupFile.openPanel(standalone: true) { url in
        navigation.openBackupURL = url
        openLibrary()
      }
    }
  }

  private func exportBackup() {
    guard !exportingBackup else { return }
    exportingBackup = true
    closePanel()
    Task { @MainActor in
      defer { exportingBackup = false }
      NSApp.activate(ignoringOtherApps: true)
      do {
        if let count = try await BackupFile.export(from: model, standalone: true) {
          feedback = "备份已导出，包含 \(count) 个附件。"
        }
      } catch {
        let alert = NSAlert()
        alert.messageText = "导出失败"
        alert.informativeText = error.localizedDescription
        alert.runModal()
      }
    }
  }

  private func launchLibrary(_ id: String?) {
    if let id { navigation.entryID = id }
    closePanel()
    openLibrary()
  }
}
