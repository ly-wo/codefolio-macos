import AppKit
import CodefolioData
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsWorkspace: View {
  @ObservedObject var model: LibraryModel
  @ObservedObject var navigation: WorkspaceNavigation
  @ObservedObject var updates: ApplicationUpdates
  @ObservedObject var tools: LibraryTools
  @ObservedObject var shortcuts: DesktopShortcut
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("animateSettingsTransitions") private var animateTransitions = true

  @State private var availableSize = SettingsWindowInfo.availableSize(for: nil)

  private var activePage: SettingsPage { SettingsPage(rawValue: navigation.settingsPage) ?? .advanced }
  private var showingUpdates: Bool { navigation.settingsPage == "updates" }
  private var shouldAnimate: Bool { animateTransitions && !reduceMotion }
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface()) }

  var body: some View {
    VStack(spacing: 0) {
      if showingUpdates {
        UpdateSettings(updates: updates)
          .scrollContentBackground(.hidden)
      } else {
        ScrollView {
          pageContent
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, activePage == .languages ? 24 : (activePage == .general ? 19 : 16))
            .padding(.bottom, activePage == .languages ? 22 : (activePage == .general ? 18 : 16))
        }
        .id(activePage)
      }
    }
    .keyframeAnimator(initialValue: 1.0, trigger: navigation.settingsPage) { [shouldAnimate] content, opacity in
      content.opacity(shouldAnimate ? opacity : 1)
    } keyframes: { _ in
      MoveKeyframe(0.45)
      CubicKeyframe(1.0, duration: 0.22)
    }
    .frame(width: min(660, availableSize.width))
    .frame(maxHeight: availableSize.height)
    .fixedSize(horizontal: false, vertical: true)
    .modifier(SettingsHeightTransition(animate: shouldAnimate))
    // Paint the full animated height even after the form has adopted its new size.
    .background(showingUpdates ? Color(nsColor: .windowBackgroundColor) : palette.canvas)
    .tint(palette.accent)
    .background(SettingsWindowInfo(
      title: showingUpdates ? "版本更新" : activePage.title,
      page: activePage,
      onSelect: { navigation.settingsPage = $0.rawValue },
      onSizeChange: { if $0 != availableSize { availableSize = $0 } }
    ))
    .onAppear { tools.attach(model) }
    .onChange(of: navigation.settingsPage) { old, new in
      if old == SettingsPage.theme.rawValue, new != old { WorkspaceThemePreview.shared.disengage() }
    }
    .alert("Codefolio", isPresented: Binding(
      get: { tools.error != nil }, set: { if !$0 { tools.error = nil } }
    )) {
      Button("好", role: .cancel) { tools.error = nil }
    } message: { Text(tools.error ?? "") }
  }

  @ViewBuilder private var pageContent: some View {
    switch activePage {
    case .general: GeneralPreferences(shortcuts: shortcuts, animateTransitions: $animateTransitions)
    case .editor: EditorSettings()
    case .sync: SyncPreferences(model: model)
    case .assistant: AssistantPreferences(shortcuts: shortcuts)
    case .theme: ThemePreferences()
    case .markdown: MarkdownPreferences()
    case .languages: LanguagePreferences()
    case .integrations: IntegrationPreferences(model: model, tools: tools)
    case .advanced:
      BackupPreferences(model: model, tools: tools) { navigation.settingsPage = "updates" }
    }
  }
}

private enum SettingsPage: String, CaseIterable {
  case general, editor, sync = "data", assistant, theme = "appearance", markdown, languages, integrations, advanced
  var itemID: NSToolbarItem.Identifier { .init(rawValue) }
  var title: String {
    switch self {
    case .general: "通用"
    case .editor: "文本编辑"
    case .sync: "同步"
    case .assistant: "助手"
    case .theme: "主题"
    case .markdown: "Markdown"
    case .languages: "语言"
    case .integrations: "集成功能"
    case .advanced: "高级"
    }
  }
  var icon: String {
    switch self {
    case .general: "gear"
    case .editor: "square.and.pencil"
    case .sync: "cloud"
    case .assistant: "creditcard"
    case .theme: "paintbrush"
    case .markdown: "m.square"
    case .languages: "ellipsis.curlybraces"
    case .integrations: "puzzlepiece.extension"
    case .advanced: "gearshape.2"
    }
  }
}

private struct SettingsHeightTransition: ViewModifier {
  let animate: Bool
  @State private var measuredHeight: CGFloat?
  @State private var displayedHeight: CGFloat?

  private struct Target: Equatable {
    let height: CGFloat?
    let animate: Bool
  }

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height in
        if height > 0 { measuredHeight = height }
      }
      .frame(height: animate ? displayedHeight : measuredHeight, alignment: .top)
      .clipped()
      .task(id: Target(height: measuredHeight, animate: animate)) {
        guard let end = measuredHeight else { return }
        guard animate, let start = displayedHeight, start != end else {
          displayedHeight = end
          return
        }
        // A content-sized Settings scene needs an actual layout height for each frame.
        let began = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
          let progress = min((ProcessInfo.processInfo.systemUptime - began) / 0.22, 1)
          let fraction = UnitCurve.easeInOut.value(at: progress)
          displayedHeight = (start + (end - start) * fraction).rounded()
          if progress >= 1 { return }
          do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        }
      }
  }
}

private struct SettingsWindowInfo: NSViewRepresentable {
  let title: String
  let page: SettingsPage
  let onSelect: (SettingsPage) -> Void
  let onSizeChange: (CGSize) -> Void

  static func availableSize(for window: NSWindow?) -> CGSize {
    let visible = (window?.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1024, height: 768)
    // SwiftUI keeps the title bar outside the measured settings content, even in a full-size content view.
    let systemTitleHeight = NSWindow.frameRect(forContentRect: .zero, styleMask: .titled).height
    let titleHeight = max(systemTitleHeight, window.map { $0.frame.height - $0.contentLayoutRect.height } ?? 0)
    return CGSize(width: visible.width - 16, height: visible.height - titleHeight - 16)
  }

  func makeNSView(context: Context) -> Reader { Reader() }

  func updateNSView(_ view: Reader, context: Context) {
    view.title = title
    view.page = page
    view.onSelect = onSelect
    view.onSizeChange = onSizeChange
    view.refresh()
  }

  final class Reader: NSView, NSToolbarDelegate {
    private let navigationBar = NSToolbar(identifier: "Codefolio.Settings")
    var title = ""
    var page: SettingsPage = .general
    var onSelect: ((SettingsPage) -> Void)?
    var onSizeChange: ((CGSize) -> Void)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self)
      guard let window else { return }
      navigationBar.delegate = self
      navigationBar.displayMode = .iconAndLabel
      window.toolbarStyle = .preference
      window.toolbar = navigationBar
      center.addObserver(self, selector: #selector(refresh(_:)), name: NSWindow.didChangeScreenNotification, object: window)
      center.addObserver(self, selector: #selector(refresh(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
      center.addObserver(self, selector: #selector(settingsWillClose(_:)), name: NSWindow.willCloseNotification, object: window)
      refresh()
    }

    @objc private func settingsWillClose(_ notification: Notification) {
      WorkspaceThemePreview.shared.disengage()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      SettingsPage.allCases.map(\.itemID)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
      guard let page = SettingsPage(rawValue: identifier.rawValue) else { return nil }
      let item = NSToolbarItem(itemIdentifier: identifier)
      item.label = page.title
      item.image = NSImage(systemSymbolName: page.icon, accessibilityDescription: nil)
      item.target = self
      item.action = #selector(selectPage(_:))
      return item
    }

    @objc private func selectPage(_ item: NSToolbarItem) {
      if let page = SettingsPage(rawValue: item.itemIdentifier.rawValue) { onSelect?(page) }
    }

    @objc func refresh(_ notification: Notification? = nil) {
      DispatchQueue.main.async { [weak self] in
        guard let self, let window else { return }
        if window.title != title { window.title = title }
        if navigationBar.selectedItemIdentifier != page.itemID {
          navigationBar.selectedItemIdentifier = page.itemID
        }
        onSizeChange?(SettingsWindowInfo.availableSize(for: window))
      }
    }
  }
}

struct PreferenceRow<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content

  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(title.isEmpty ? "" : "\(title):").frame(width: 140, alignment: .trailing)
      content.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

enum SnippetListPreview: String, CaseIterable, Identifiable {
  case note = "仅备注", code = "仅正文", both = "备注和正文"
  var id: Self { self }
}

enum SnippetListCategory: String, CaseIterable, Identifiable {
  case folder = "文件夹", language = "语言"
  var id: Self { self }
}

private struct GeneralPreferences: View {
  @ObservedObject var shortcuts: DesktopShortcut
  @Binding var animateTransitions: Bool
  @AppStorage("autoSortCollections") private var autoSort = true
  @AppStorage("showSnippetListPreview") private var showPreview = false
  @AppStorage("snippetListPreview") private var preview = SnippetListPreview.note
  @AppStorage("showSnippetListTags") private var showTags = true
  @AppStorage("showSnippetListCategory") private var showCategory = true
  @AppStorage("snippetListCategory") private var category = SnippetListCategory.folder
  @AppStorage("alwaysShowSnippetNote") private var showNote = true
  @AppStorage("optimizeImageAttachments") private var optimizeImages = false
  @AppStorage("showLibrarySidebar") private var sidebar = true
  @AppStorage("snippetListCompact") private var compact = false
  @AppStorage("snippetListIncludesSubfolders") private var includeSubfolders = true
  @AppStorage("tagListDisplay") private var tags = TagListDisplay.all
  @AppStorage("defaultSnippetLanguage") private var defaultLanguage = "Plain text"
  @AppStorage("disabledLanguages") private var disabledLanguages = Data()
  @State private var launchesAtLogin = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PreferenceRow("启动") {
        VStack(alignment: .leading, spacing: 5) {
          Toggle("登录时启动 Codefolio", isOn: Binding(get: { launchesAtLogin }, set: setLogin))
          if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        PreferenceRow("边栏") {
          VStack(alignment: .leading, spacing: 6) {
            Toggle("显示资料库边栏", isOn: $sidebar)
            Toggle("自动排序文件夹和智能分组", isOn: $autoSort)
          }
        }
        PreferenceRow("设置窗口") {
          Toggle("平滑过渡动画", isOn: $animateTransitions)
        }
      }
      PreferenceRow("片段列表") {
        VStack(alignment: .leading, spacing: 2) {
          Toggle("紧凑模式", isOn: $compact)
            .padding(.bottom, 2)
          HStack(spacing: 8) {
            Toggle("显示预览", isOn: $showPreview).frame(width: 120, alignment: .leading)
            Picker("预览内容", selection: $preview) {
              ForEach(SnippetListPreview.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 170).disabled(!showPreview)
          }
          HStack(spacing: 8) {
            Toggle("显示标签", isOn: $showTags).frame(width: 120, alignment: .leading)
            Picker("标签显示方式", selection: $tags) {
              ForEach(TagListDisplay.allCases.filter { $0 != .hidden }) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 170).disabled(!showTags)
          }
          HStack(spacing: 8) {
            Toggle("显示分类", isOn: $showCategory).frame(width: 120, alignment: .leading)
            Picker("列表分类", selection: $category) {
              ForEach(SnippetListCategory.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 170).disabled(!showCategory)
          }
          Toggle("包含子文件夹中的片段", isOn: $includeSubfolders)
            .padding(.top, 2)
        }
      }
      PreferenceRow("编辑器") {
        VStack(alignment: .leading, spacing: 6) {
          Toggle("始终显示空备注区域", isOn: $showNote)
          Toggle("自动优化过大的图片附件", isOn: $optimizeImages)
          Text("适用于新加入的图片，原文件保持不变。").font(.caption).foregroundStyle(.secondary)
        }
      }
      PreferenceRow("默认语言") {
        VStack(alignment: .leading, spacing: 9) {
          Picker("默认语言", selection: $defaultLanguage) {
            ForEach(availableLanguages(disabledLanguages, including: defaultLanguage), id: \.self) { Text($0).tag($0) }
          }.labelsHidden().frame(width: 230, height: 24)
          Text("右键点按资料库中的文件夹，选择“默认语言”可单独设置。")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      VStack(alignment: .leading, spacing: 9) {
        PreferenceRow("快速查找") { ShortcutRecorder(shortcuts: shortcuts, action: .quick, labelWidth: 105) }
        PreferenceRow("显示主窗口") {
          ShortcutRecorder(shortcuts: shortcuts, action: .library, labelWidth: 105)
        }
      }
    }
    .onAppear {
      if tags == .hidden { showTags = false; tags = .all }
      launchesAtLogin = SMAppService.mainApp.status == .enabled }
  }

  private func setLogin(_ value: Bool) {
    do {
      if value { try SMAppService.mainApp.register() }
      else { try SMAppService.mainApp.unregister() }
      error = SMAppService.mainApp.status == .requiresApproval ? "请在系统设置的「登录项」中批准。" : nil
    } catch { self.error = error.localizedDescription }
    launchesAtLogin = SMAppService.mainApp.status == .enabled
  }
}

