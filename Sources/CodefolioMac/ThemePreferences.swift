import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct ThemeArchive: Codable {
  var format = "codefolio-theme-1"
  let theme: EditorTheme

  func validated() throws -> EditorTheme {
    let colors = [theme.background, theme.text, theme.current, theme.selection]
      + theme.tokens.values + theme.overrides.colors.values + (theme.overrides.inactiveColors ?? [:]).values
    guard format == "codefolio-theme-1", !theme.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          theme.title.count <= 80, colors.allSatisfy({ $0 <= 0xffffff }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return theme
  }
}

struct ThemePreferences: View {
  private var store = StoredWorkspaceTheme()
  @AppStorage("translucentSidebar") private var defaultTranslucent = true
  @AppStorage("accentSidebarIcons") private var defaultIcons = true
  @Environment(\.colorScheme) private var scheme
  @State private var draft = EditorTheme.presets[0]
  @State private var advanced = false
  @State private var renaming = false
  @State private var name = ""
  @State private var deleting = false
  @State private var resetting = false
  @State private var importing = false
  @State private var exporting = false
  @State private var export = ExportFile()
  @State private var error: String?
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme) }
  private var savedTheme: EditorTheme? { store.themes.first { $0.id == draft.id } }
  private var dirty: Bool { draft != savedTheme }

  var body: some View {
    VStack(spacing: 13) {
      HStack(alignment: .top, spacing: 15) {
        library
        VStack(spacing: 9) {
          syntaxTable
          HStack {
            VStack(alignment: .leading, spacing: 5) {
              Toggle(ThemeOption.translucentSidebar.title, isOn: option(.translucentSidebar, defaultTranslucent))
              Toggle(ThemeOption.accentIcons.title, isOn: option(.accentIcons, defaultIcons))
            }
            Spacer()
            Button("高级…") { advanced = true }.accessibilityLabel("高级主题设置")
          }
        }
      }
      HStack(spacing: 9) {
        management
        Picker("外观", selection: Binding(get: { store.mode }, set: chooseMode)) {
          ForEach(ThemeMode.allCases) { Text($0.rawValue).tag($0) }
        }.labelsHidden().frame(width: 132)
        if store.mode == .single && store.single != draft.id {
          Button("使用所选主题") { useSelectedTheme() }
        }
        Spacer()
        Button("放弃更改") { resetDraft() }.disabled(!dirty)
        Button("应用", action: apply).buttonStyle(.borderedProminent).disabled(!dirty)
      }
    }
    .onAppear { draft = store.active(for: scheme) }
    .sheet(isPresented: $advanced) {
      ThemeAdvancedSettings(theme: draft, defaultIcons: defaultIcons, defaultTranslucent: defaultTranslucent) { value in
        draft = value
      }
    }
    .alert("重新命名主题", isPresented: $renaming) {
      TextField("名称", text: $name)
      Button("取消", role: .cancel) {}
      Button("保存") {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        draft.title = distinct(title, ignoring: draft.id)
        apply()
      }
    }
    .confirmationDialog("移除此主题？", isPresented: $deleting, titleVisibility: .visible) {
      Button("移除", role: .destructive, action: remove)
    } message: { Text(draft.title) }
    .confirmationDialog("还原所有主题？", isPresented: $resetting, titleVisibility: .visible) {
      Button("还原为默认", role: .destructive) {
        store.data = Data()
        store.removed = Data()
        store.light = "paper"
        store.dark = "graphite"
        store.single = "paper"
        store.mode = .system
        store.legacy = "system"
        resetDraft()
      }
    } message: { Text("会清除自定主题，恢复所有内置主题和首选主题设置。") }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      do {
        let bytes = try readScoped(result.get(), maximum: 256_000)
        let theme = try JSONDecoder().decode(ThemeArchive.self, from: bytes).validated()
        create(from: theme, title: theme.title)
      } catch { self.error = "无法导入 Codefolio 主题。\(error.localizedDescription)" }
    }
    .fileExporter(isPresented: $exporting, document: export, contentType: .json,
                  defaultFilename: "Codefolio-theme") { result in
      if case let .failure(error) = result { self.error = error.localizedDescription }
    }
    .alert("主题", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
      Button("好") { error = nil }
    } message: { Text(error ?? "") }
  }

  private var library: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(store.themes) { theme in
          Button {
            draft = theme
          } label: {
            HStack(spacing: 9) {
              thumbnail(theme)
              VStack(alignment: .leading, spacing: 2) {
                Text(theme.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if let description = assignment(for: theme.id) {
                  Text(description).font(.caption2).foregroundStyle(.secondary)
                }
              }
              Spacer(minLength: 0)
            }.padding(.horizontal, 9).frame(height: 39)
              .background(draft.id == theme.id ? palette.selection : .clear)
              .contentShape(Rectangle())
          }.buttonStyle(.plain)
            .disabled(dirty && draft.id != theme.id)
            .accessibilityAddTraits(draft.id == theme.id ? .isSelected : [])
        }
      }
    }.frame(width: 171, height: 337)
      .background(palette.panel, in: RoundedRectangle(cornerRadius: 7))
      .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(palette.line).allowsHitTesting(false) }
      .clipShape(.rect(cornerRadius: 7))
  }

  private var syntaxTable: some View {
    VStack(spacing: 0) {
      ThemeTableHeader(title: "代码高亮类别", colorColumn: true)
      ForEach(Array(SyntaxCategory.allCases.enumerated()), id: \.element) { index, category in
        let enabled = !draft.disabled.contains(category)
        HStack(spacing: 0) {
          Text(category.title).font(.system(.caption, design: .monospaced))
            .foregroundStyle(enabled ? categoryColor(category).wrappedValue : palette.muted)
          Spacer()
          Toggle("启用\(category.title)", isOn: Binding(
            get: { !draft.disabled.contains(category) },
            set: { if $0 { draft.disabled.remove(category) } else { draft.disabled.insert(category) } }
          )).labelsHidden().frame(width: ThemeTableHeader.toggleWidth)
          ColorPicker(category.title + "颜色", selection: categoryColor(category), supportsOpacity: false)
            .labelsHidden().disabled(!enabled).frame(width: ThemeTableHeader.colorWidth)
        }.padding(.horizontal, 10).frame(height: 21)
          .background(index.isMultiple(of: 2) ? palette.canvas : palette.panel)
      }
      Divider()
      HStack(spacing: 8) {
        swatch("背景", $draft.background)
        swatch("纯文本", $draft.text)
        swatch("当前行", $draft.current)
        swatch("选区", $draft.selection)
      }.padding(.vertical, 6)
    }.background(palette.panel)
      .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(palette.line).allowsHitTesting(false) }
      .clipShape(.rect(cornerRadius: 7))
  }

  private var management: some View {
    Menu {
      Button("设为浅色主题") { store.light = draft.id }.disabled(store.light == draft.id || dirty)
      Button("设为深色主题") { store.dark = draft.id }.disabled(store.dark == draft.id || dirty)
      if store.mode == .single {
        Button("用作单个主题", action: useSelectedTheme).disabled(store.single == draft.id)
      }
      Divider()
      Button("重新命名“\(draft.title)”…") { name = draft.title; renaming = true }.disabled(dirty)
      Button("复制“\(draft.title)”") { create(from: draft, title: draft.title + " 副本") }
      Button("移除“\(draft.title)”…") { deleting = true }.disabled(dirty || store.themes.count < 2)
      Menu("从模板新建") {
        ForEach(EditorTheme.presets) { theme in
          Button(theme.title) { create(from: theme, title: theme.title + " 自定") }
        }
      }.disabled(dirty)
      Divider()
      Button("导入主题…") { importing = true }.disabled(dirty)
      Button("导出主题…") {
        do {
          export = ExportFile(try JSONEncoder().encode(ThemeArchive(theme: draft)))
          exporting = true
        } catch { self.error = error.localizedDescription }
      }
      Button("全部还原…") { resetting = true }
    } label: {
      Label("主题管理", systemImage: "gearshape").labelStyle(.iconOnly)
    }
    .fixedSize().accessibilityLabel("主题管理")
  }

  private func assignment(for id: String) -> String? {
    if store.mode == .single && store.single == id { return "当前使用" }
    if store.light == id && store.dark == id { return "首选浅色 / 深色" }
    if store.light == id { return "首选浅色" }
    if store.dark == id { return "首选深色" }
    return nil
  }

  private func categoryColor(_ category: SyntaxCategory) -> Binding<Color> {
    Binding(get: { Color(themeRGB: draft.tokenRGB(category)) },
            set: { if let value = $0.themeRGB { draft.tokens[category] = value } })
  }

  private func option(_ key: ThemeOption, _ fallback: Bool) -> Binding<Bool> {
    Binding(get: { draft.overrides.option(key, fallback: fallback) }, set: { value in
      var options = draft.overrides
      options.options[key.rawValue] = value
      draft.interface = options
    })
  }

  private func swatch(_ title: String, _ value: Binding<UInt32>) -> some View {
    VStack(spacing: 3) {
      ColorPicker(title, selection: Binding(get: { Color(themeRGB: value.wrappedValue) },
        set: { if let color = $0.themeRGB { value.wrappedValue = color } }), supportsOpacity: false).labelsHidden()
      Text(title).font(.caption2).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity)
  }

  private func thumbnail(_ theme: EditorTheme) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      ForEach([SyntaxCategory.comment, .keyword, .number, .string]) { category in
        Capsule().fill(theme.color(for: category) ?? Color(themeRGB: theme.text))
          .frame(width: category == .string ? 11 : 19, height: 2)
      }
    }.frame(width: 33, height: 28)
      .background(Color(themeRGB: theme.background), in: .rect(cornerRadius: 5))
      .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(palette.line) }
  }

  private func resetDraft() {
    draft = store.themes.first { $0.id == draft.id } ?? store.active(for: scheme)
  }

  private func chooseMode(_ mode: ThemeMode) {
    store.mode = mode
    if mode == .single { useSelectedTheme() } else { store.legacy = "system" }
  }

  private func useSelectedTheme() {
    if dirty { apply() }
    store.single = draft.id
  }

  private func apply() {
    var themes = (try? JSONDecoder().decode([String: EditorTheme].self, from: store.data)) ?? [:]
    themes[draft.id] = draft
    if let data = try? JSONEncoder().encode(themes) { store.data = data }
  }

  private func distinct(_ title: String, ignoring: String? = nil) -> String {
    let existing = Set(store.themes.filter { $0.id != ignoring }.map { $0.title.lowercased() })
    var value = String(title.prefix(74))
    var counter = 2
    while existing.contains(value.lowercased()) {
      value = String(title.prefix(74)) + " " + String(counter)
      counter += 1
    }
    return value
  }

  private func create(from template: EditorTheme, title: String) {
    draft = template
    draft.id = UUID().uuidString.lowercased()
    draft.title = distinct(title)
    apply()
  }

  private func remove() {
    var hidden = store.hidden
    var saved = (try? JSONDecoder().decode([String: EditorTheme].self, from: store.data)) ?? [:]
    if EditorTheme.presets.contains(where: { $0.id == draft.id }) { hidden.insert(draft.id) }
    saved.removeValue(forKey: draft.id)
    guard let updated = try? JSONEncoder().encode(saved), let removed = try? JSONEncoder().encode(hidden) else { return }
    let remaining = EditorTheme.catalog(updated, hidden: hidden)
    guard let first = remaining.first else { return }
    let removedID = draft.id
    store.data = updated
    store.removed = removed
    if store.light == removedID { store.light = (remaining.first { !$0.dark } ?? first).id }
    if store.dark == removedID { store.dark = (remaining.first { $0.dark } ?? first).id }
    if store.single == removedID { store.single = (scheme == .dark ? store.dark : store.light) }
    draft = store.active(for: scheme)
  }
}

struct ThemeTableHeader: View {
  static let toggleWidth: CGFloat = 55
  static let colorWidth: CGFloat = 72
  let title: String
  let colorColumn: Bool

  var body: some View {
    HStack(spacing: 0) {
      Text(title)
      Spacer()
      Text(colorColumn ? "使用" : "值").frame(width: Self.toggleWidth)
      if colorColumn { Text("颜色").frame(width: Self.colorWidth) }
    }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
      .padding(.horizontal, 10).frame(height: 25)
    Divider()
  }
}
