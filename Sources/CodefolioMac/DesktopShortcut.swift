import AppKit
import Carbon
import CodefolioData
import OSLog
import SwiftUI

@Observable
final class AssistantSearch {
  var query = ""

  func prepareForOpening() {
    if UserDefaults.standard.bool(forKey: "assistantClearSearch") { query = "" }
  }
}

@MainActor
final class DesktopShortcut: NSObject, NSApplicationDelegate, ObservableObject {
  let updates = ApplicationUpdates()
  private var hotKeys: [SystemShortcutAction: EventHotKeyRef] = [:]
  @Published private var configured: [SystemShortcutAction: SystemShortcut] = [:]
  private var handler: EventHandlerRef?
  private var panel: NSPanel?
  @Published private(set) var menuBarIcon = MenuBarIcon()
  private var statusItem: NSStatusItem?
  private var periodicSync: Task<Void, Never>?
  private let popover = NSPopover()
  private let search = AssistantSearch()
  private let logger = Logger(subsystem: "app.codefolio.native.mac", category: "shortcuts")
  private var showWorkspace: (() -> Void)?
  private var showSettings: (() -> Void)?
  private weak var model: LibraryModel?
  private weak var navigation: WorkspaceNavigation?

  func configure(model: LibraryModel, navigation: WorkspaceNavigation, showWorkspace: @escaping () -> Void,
                 showSettings: @escaping () -> Void) {
    self.model = model
    self.navigation = navigation
    self.showWorkspace = showWorkspace
    self.showSettings = showSettings
    if periodicSync == nil {
      periodicSync = Task { [weak model] in
        while !Task.isCancelled {
          await model?.sync()
          do { try await Task.sleep(for: .seconds(30)) } catch { break }
        }
      }
    }
    guard handler == nil else { return }
    var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let context = Unmanaged.passUnretained(self).toOpaque()
    let installation = InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
      guard let event, let context else { return OSStatus(eventNotHandledErr) }
      var identifier = EventHotKeyID()
      let result = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                     nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
      guard result == noErr, identifier.signature == 0x43464f4c, [1, 2].contains(identifier.id) else {
        return OSStatus(eventNotHandledErr)
      }
      let shortcut = Unmanaged<DesktopShortcut>.fromOpaque(context).takeUnretainedValue()
      let id = identifier.id
      Task { @MainActor in
        if id == SystemShortcutAction.quick.id { shortcut.togglePanel() }
        else { shortcut.showWorkspace?() }
      }
      return noErr
    }, 1, &event, context, &handler)
    guard installation == noErr else {
      logger.warning("Could not install the system shortcut handler: \(installation)")
      return
    }
    for action in SystemShortcutAction.allCases {
      if let value = binding(for: action), !register(value, for: action) {
        logger.warning("A saved shortcut is unavailable: \(action.rawValue)")
      }
    }
  }

  func binding(for action: SystemShortcutAction) -> SystemShortcut? {
    if let data = UserDefaults.standard.data(forKey: action.defaultsKey) {
      return try? JSONDecoder().decode(SystemShortcut.self, from: data)
    }
    return action.initial
  }

  func setBinding(_ value: SystemShortcut?, for action: SystemShortcutAction) -> Bool {
    let previous = binding(for: action)
    if value == previous { return true }
    if let ref = hotKeys.removeValue(forKey: action) { UnregisterEventHotKey(ref) }
    if let value, !register(value, for: action) {
      if let previous { _ = register(previous, for: action) }
      return false
    }
    if let value, let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: action.defaultsKey) }
    else { UserDefaults.standard.set(Data(), forKey: action.defaultsKey) }
    configured[action] = value
    return true
  }

  private func register(_ value: SystemShortcut, for action: SystemShortcutAction) -> Bool {
    var reference: EventHotKeyRef?
    let identifier = EventHotKeyID(signature: 0x43464f4c, id: action.id)
    let result = RegisterEventHotKey(value.keyCode, value.modifiers, identifier, GetEventDispatcherTarget(), 0, &reference)
    if result == noErr { hotKeys[action] = reference }
    return result == noErr
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let defaults = UserDefaults.standard
    if defaults.bool(forKey: "localDiagnostics") {
      defaults.set(defaults.integer(forKey: "diagnosticLaunchCount") + 1, forKey: "diagnosticLaunchCount")
    }
    updates.start()
    setMenuBarVisible(UserDefaults.standard.object(forKey: "showMenuBarHelper") as? Bool ?? true)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  func setMenuBarIcon(_ style: MenuBarIcon.Style, png: Data? = nil) {
    var next = menuBarIcon
    if let png { next.customPNG = png }
    guard style != .custom || next.customPNG != nil else { return }
    next.style = style
    next.save()
    menuBarIcon = next
    statusItem?.button?.image = next.image(for: style)
  }

  func setMenuBarVisible(_ visible: Bool) {
    if !visible {
      popover.close()
      if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
      statusItem = nil
      return
    }
    guard statusItem == nil else { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.autosaveName = "CodefolioQuickAccess"
    item.button?.image = menuBarIcon.image(for: menuBarIcon.style)
    item.button?.setAccessibilityLabel("Codefolio 快速查找")
    item.button?.toolTip = "Codefolio 快速查找"
    item.button?.target = self
    item.button?.action = #selector(toggleStatusPopover)
    statusItem = item
    popover.behavior = .transient
  }

  func applicationWillTerminate(_ notification: Notification) {
    periodicSync?.cancel()
    for hotKey in hotKeys.values { UnregisterEventHotKey(hotKey) }
    if let handler { RemoveEventHandler(handler) }
  }

  func togglePanel() {
    if let panel, panel.isVisible {
      panel.orderOut(nil)
      return
    }
    popover.close()
    guard let root = quickAccess(close: { [weak self] in self?.panel?.orderOut(nil) }) else { return }
    search.prepareForOpening()
    let window = ShortcutPanel(contentRect: .zero,
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
    window.title = "Codefolio 快速查找"
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.isFloatingPanel = true
    window.hidesOnDeactivate = true
    window.level = .floating
    window.isReleasedWhenClosed = false
    window.contentViewController = NSHostingController(rootView: root.modifier(ApplyWorkspaceTheme()).clipShape(.rect(cornerRadius: 12)))
    if let size = window.contentView?.fittingSize, size.height > 1 { window.setContentSize(size) }
    window.center()
    panel = window
    window.makeKeyAndOrderFront(nil)
  }

  @objc private func toggleStatusPopover() {
    if popover.isShown {
      popover.close()
      return
    }
    guard let button = statusItem?.button else { return }
    if popover.contentViewController == nil {
      let visibleHeight = button.window?.screen?.visibleFrame.height ?? 720
      guard let root = quickAccess(menuBarCaptureHeight: min(596, visibleHeight - 32),
                                   close: { [weak self] in self?.popover.close() }) else { return }
      let controller = NSHostingController(rootView: root.modifier(ApplyWorkspaceTheme()))
      controller.sizingOptions = [.preferredContentSize]
      popover.contentViewController = controller
    }
    panel?.orderOut(nil)
    search.prepareForOpening()
    NSApp.activate(ignoringOtherApps: true)
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeKey()
  }

  private func quickAccess(menuBarCaptureHeight: CGFloat? = nil, close: @escaping () -> Void) -> QuickAccess? {
    guard let model, let navigation else { return nil }
    return QuickAccess(model: model, navigation: navigation, openLibrary: { [weak self] in
      self?.showWorkspace?()
    }, openSettings: { [weak self] in
      self?.showSettings?()
    }, closePanel: close, menuBarCaptureHeight: menuBarCaptureHeight, search: search)
  }
}

private final class ShortcutPanel: NSPanel {
  override var canBecomeKey: Bool { true }
}
