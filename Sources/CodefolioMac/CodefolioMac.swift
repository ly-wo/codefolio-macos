import AppKit
import SwiftUI
import CodefolioData

@main
struct CodefolioMac: App {
  @Environment(\.openWindow) private var openWindow
  @StateObject private var model = LibraryModel(service: "app.codefolio.native.mac")
  @StateObject private var navigation = WorkspaceNavigation()
  @StateObject private var tools = LibraryTools()
  @State private var commandRouter = LibraryCommandRouter()
  @AppStorage("showDock") private var showDock = true
  @NSApplicationDelegateAdaptor(DesktopShortcut.self) private var shortcut
  private var updates: ApplicationUpdates { shortcut.updates }

  init() {
    LanguageCatalog.migratePreferences(.standard)
  }

  var body: some Scene {
    WindowGroup("Codefolio", id: "library") {
      LibraryWorkspace(model: model, navigation: navigation, commandRouter: commandRouter, openQuick: shortcut.togglePanel)
        .frame(minWidth: 690, minHeight: 450)
        .modifier(ApplyWorkspaceTheme())
        .background(ShortcutConfiguration(model: model, navigation: navigation, shortcut: shortcut))
        .onAppear {
          NSApp.setActivationPolicy(showDock ? .regular : .accessory)
          tools.attach(model)
        }
        .onOpenURL(perform: openItem)
    }
    .defaultSize(width: 1200, height: 760)
    .windowStyle(.hiddenTitleBar)
    .commands {
      LibraryCommands(router: commandRouter, openQuick: shortcut.togglePanel, navigation: navigation, updates: updates)
    }

    WindowGroup("Codefolio 片段", id: SnippetLink.windowID, for: String.self) { $id in
      if let id {
        LibraryWorkspace(model: model, navigation: navigation, commandRouter: commandRouter,
                         openQuick: shortcut.togglePanel, snippetID: id)
          .frame(minWidth: 390, minHeight: 300)
          .modifier(ApplyWorkspaceTheme())
          .onOpenURL(perform: openItem)
      }
    }
    .defaultSize(width: 800, height: 600)
    .windowStyle(.hiddenTitleBar)

    Settings {
      SettingsWorkspace(model: model, navigation: navigation, updates: updates, tools: tools,
                        shortcuts: shortcut)
        .modifier(ApplyWorkspaceTheme())
    }
    .windowResizability(.contentSize)
  }

  private func openItem(_ url: URL) {
    if url.isFileURL, url.pathExtension.lowercased() == Ledger.fileExtension {
      NSApp.keyWindow?.makeFirstResponder(nil)
      do { try model.openLibrary(at: url) }
      catch { model.error = error.localizedDescription }
      presentLibrary(using: openWindow)
      return
    }
    if url.isFileURL, url.pathExtension.lowercased() == LibraryBackup.fileExtension {
      navigation.openBackupURL = url
      presentLibrary(using: openWindow)
      return
    }
    guard let id = SnippetLink.id(from: url) else { return }
    guard model.ledger.entries[id]?.kind == "snippet" else {
      model.error = "此资料库里没有这个片段。"
      return
    }
    openWindow(id: SnippetLink.windowID, value: id)
  }
}

enum SnippetLink {
  static let windowID = "snippet"

  static func url(for id: String) -> URL {
    var parts = URLComponents()
    parts.scheme = "codefolio"
    parts.host = "snippet"
    parts.path = "/" + id
    return parts.url!
  }

  static func id(from url: URL) -> String? {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.scheme == "codefolio", parts.host == "snippet",
          parts.user == nil, parts.password == nil, parts.port == nil,
          parts.query == nil, parts.fragment == nil,
          parts.path.hasPrefix("/"), let id = UUID(uuidString: String(parts.path.dropFirst()))
    else { return nil }
    return id.uuidString.lowercased()
  }
}

struct LibraryCommandActions {
  var newSnippet: () -> Void
  var focusSearch: () -> Void
  var insertSearchFilter: () -> Void
  var toggleSidebar: () -> Void
}

@MainActor
final class LibraryCommandRouter {
  private(set) var actions: LibraryCommandActions?
  private weak var activeWindow: NSWindow?

  func update(window: NSWindow, actions: LibraryCommandActions) {
    guard window.isKeyWindow else {
      remove(window)
      return
    }
    activeWindow = window
    self.actions = actions
  }

  func remove(_ window: NSWindow) {
    guard activeWindow === window else { return }
    activeWindow = nil
    actions = nil
  }
}

private struct LibraryCommands: Commands {
  let router: LibraryCommandRouter
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings
  let openQuick: () -> Void
  let navigation: WorkspaceNavigation
  @ObservedObject var updates: ApplicationUpdates

  var body: some Commands {
    CommandGroup(after: .appInfo) {
      Button("检查更新…") {
        if updates.source == nil || !updates.canCheck {
          navigation.settingsPage = "updates"
          openSettings()
        } else {
          updates.check()
        }
      }
      .disabled(updates.isBusy)
    }
    CommandGroup(replacing: .newItem) {
      Button("新建片段") { router.actions?.newSnippet() }
        .keyboardShortcut("n")
      Button("新建资料库窗口") { openWindow(id: "library") }
        .keyboardShortcut("n", modifiers: [.command, .shift])
    }
    CommandGroup(after: .textEditing) {
      Button("搜索资料库") { router.actions?.focusSearch() }
        .keyboardShortcut("f")
      Button("插入搜索过滤条件…") { router.actions?.insertSearchFilter() }
        .keyboardShortcut(.escape, modifiers: .option)
      Button("快速查找", action: openQuick)
        .keyboardShortcut("k")
    }
    CommandGroup(replacing: .sidebar) {
      Button("切换资料库侧栏") { router.actions?.toggleSidebar() }
        .keyboardShortcut("s", modifiers: [.control, .command])
    }
  }
}

let libraryHeaderHeight: CGFloat = 50

struct LibraryWindowChrome: NSViewRepresentable {
  let router: LibraryCommandRouter
  let actions: LibraryCommandActions

  func makeNSView(context: Context) -> ChromeView { ChromeView(router: router, actions: actions) }

  func updateNSView(_ view: ChromeView, context: Context) {
    view.actions = actions
    view.updateCommandTarget()
  }

  final class ChromeView: NSView {
    private weak var router: LibraryCommandRouter?
    var actions: LibraryCommandActions

    init(router: LibraryCommandRouter, actions: LibraryCommandActions) {
      self.router = router
      self.actions = actions
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("The library window is created by SwiftUI.") }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        if window !== newWindow {
          // The window may already be tearing down. Detach its commands before returning to AppKit.
          router?.remove(window)
        }
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }

      NotificationCenter.default.addObserver(self, selector: #selector(updateCommandTarget),
                                             name: NSWindow.didBecomeKeyNotification, object: window)
      NotificationCenter.default.addObserver(self, selector: #selector(updateCommandTarget),
                                             name: NSWindow.didResignKeyNotification, object: window)
      updateCommandTarget()

      let identifier = NSToolbar.Identifier("Codefolio.LibraryChrome")
      guard window.toolbar?.identifier != identifier else { return }

      // Use the native unified toolbar height for the window buttons.
      // Library actions are hosted by the individual panes.
      let toolbar = NSToolbar(identifier: identifier)
      toolbar.showsBaselineSeparator = false
      window.toolbar = toolbar
      window.toolbarStyle = .unified
      window.titlebarAppearsTransparent = true
    }

    @objc func updateCommandTarget() {
      Task { @MainActor [weak self] in
        guard let self, let window else { return }
        router?.update(window: window, actions: actions)
      }
    }
  }
}

struct LibraryWindowDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> DragView { DragView() }
  func updateNSView(_ view: DragView, context: Context) {}

  final class DragView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
      window?.performDrag(with: event)
    }
  }
}

private struct ShortcutConfiguration: View {
  @ObservedObject var model: LibraryModel
  let navigation: WorkspaceNavigation
  let shortcut: DesktopShortcut
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    Color.clear.onAppear {
      let open = openWindow
      let settings = openSettings
      shortcut.configure(model: model, navigation: navigation, showWorkspace: {
        presentLibrary(using: open)
      }, showSettings: {
        NSApp.activate(ignoringOtherApps: true)
        settings()
      })
    }.accessibilityHidden(true)
  }
}

@MainActor
func presentLibrary(using open: OpenWindowAction) {
  if let window = NSApp.windows.first(where: { $0.title == "Codefolio" && !($0 is NSPanel) }) {
    window.makeKeyAndOrderFront(nil)
  } else {
    open(id: "library")
  }
  NSApp.activate(ignoringOtherApps: true)
}
