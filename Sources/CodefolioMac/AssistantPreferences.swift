import AppKit
import Carbon
import SwiftUI

enum QuickAction: String, CaseIterable, Identifiable {
  case copy = "复制当前子片段", open = "在主窗口中打开", preview = "切换预览", none = "不执行操作"
  var id: Self { self }

  static func primary(_ saved: String, legacyOpens: Bool) -> Self {
    Self(rawValue: saved) ?? (legacyOpens ? .open : .copy)
  }
}

enum QuickPreviewSize: String, CaseIterable, Identifiable {
  case compact = "小", medium = "适中", large = "大"
  var id: Self { self }
  var lines: Int { self == .compact ? 4 : self == .medium ? 9 : 16 }
}

enum SystemShortcutAction: String, CaseIterable {
  case quick, library
  var id: UInt32 { self == .quick ? 1 : 2 }
  var defaultsKey: String { "systemShortcut." + rawValue }
  var initial: SystemShortcut? {
    self == .quick ? SystemShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | shiftKey), label: "⌥⇧空格") : nil
  }
}

struct SystemShortcut: Codable, Equatable {
  let keyCode: UInt32
  let modifiers: UInt32
  let label: String

  init(keyCode: UInt32, modifiers: UInt32, label: String) {
    self.keyCode = keyCode
    self.modifiers = modifiers
    self.label = label
  }

  init?(event: NSEvent) {
    let flags = event.modifierFlags
    guard !flags.intersection([.control, .option, .command]).isEmpty, !event.isARepeat else { return nil }
    let key: String
    switch Int(event.keyCode) {
    case kVK_Space: key = "空格"
    case kVK_Return: key = "↩"
    case kVK_Tab: key = "⇥"
    case kVK_LeftArrow: key = "←"
    case kVK_RightArrow: key = "→"
    case kVK_UpArrow: key = "↑"
    case kVK_DownArrow: key = "↓"
    default:
      guard let characters = event.charactersIgnoringModifiers?.uppercased(),
            characters.count == 1,
            characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
            let scalar = characters.unicodeScalars.first, scalar.value < 0xf700 || scalar.value > 0xf8ff
      else { return nil }
      key = characters
    }
    let mapping: [(NSEvent.ModifierFlags, Int, String)] = [
      (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
    ]
    let active = mapping.filter { flags.contains($0.0) }
    self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(active.reduce(0) { $0 | $1.1 }),
              label: active.map(\.2).joined() + key)
  }
}

struct ShortcutRecorder: View {
  @ObservedObject var shortcuts: DesktopShortcut
  let action: SystemShortcutAction
  var labelWidth: CGFloat = 118
  @State private var monitor: Any?
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Button {
          if monitor == nil { start() } else { stop() }
        } label: {
          Text(monitor == nil ? shortcuts.binding(for: action)?.label ?? "录制快捷键" : "按下快捷键…")
            .frame(minWidth: labelWidth)
        }.accessibilityIdentifier("shortcut-" + action.rawValue)
        Menu {
          Button("恢复默认") { change(action.initial) }
          Button("清除快捷键") { change(nil) }
        } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
          .accessibilityLabel("快捷键选项")
      }
      if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
    }
    .onDisappear(perform: stop)
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
  }

  private func start() {
    error = nil
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      if event.keyCode == UInt16(kVK_Escape) { stop(); return nil }
      guard let binding = SystemShortcut(event: event) else {
        error = "请同时按住 ⌃、⌥ 或 ⌘。"
        return nil
      }
      change(binding)
      stop()
      return nil
    }
  }

  private func change(_ shortcut: SystemShortcut?) {
    error = shortcuts.setBinding(shortcut, for: action) ? nil : "该快捷键已被占用，请选择其他组合。"
  }

  private func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}

struct AssistantPreferences: View {
  @ObservedObject var shortcuts: DesktopShortcut
  @AppStorage("showMenuBarHelper") private var showMenuBar = true
  @AppStorage("showDock") private var showDock = true
  @AppStorage("assistantClearSearch") private var clearSearch = false
  @AppStorage("assistantPreviewOnOpen") private var previewOnOpen = false
  @AppStorage("assistantReturnOpens") private var legacyOpens = false
  @AppStorage("assistantPrimaryAction") private var primary = ""
  @AppStorage("assistantOptionAction") private var option = QuickAction.open
  @AppStorage("assistantCommandAction") private var command = QuickAction.none
  @AppStorage("assistantCustomFilter") private var custom = false
  @AppStorage("assistantDefaultFilter") private var filter = ""
  @AppStorage("assistantPreviewSize") private var previewSize = QuickPreviewSize.medium
  @State private var filterEditor = false

  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      PreferenceRow("外观") {
        VStack(alignment: .leading, spacing: 6) {
          Toggle("菜单栏助手", isOn: $showMenuBar).toggleStyle(.switch).controlSize(.small)
            .onChange(of: showMenuBar) { shortcuts.setMenuBarVisible(showMenuBar) }
          Text("从菜单栏搜索或速记片段。").font(.caption).foregroundStyle(.secondary)
          Toggle("隐藏 Dock 图标", isOn: Binding(get: { !showDock }, set: { value in
            showDock = !value
            NSApp.setActivationPolicy(showDock ? .regular : .accessory)
          }))
          Toggle("打开助手时清除搜索词", isOn: $clearSearch)
        }
      }
      PreferenceRow("菜单栏图标") { MenuBarIconPicker(shortcuts: shortcuts) }
      PreferenceRow("默认片段") {
        HStack {
          Picker("默认片段", selection: $custom) {
            Text("所有片段").tag(false)
            Text("自定义过滤条件").tag(true)
          }.labelsHidden().pickerStyle(.radioGroup)
          Button("编辑…") { filterEditor.toggle() }.disabled(!custom)
            .popover(isPresented: $filterEditor) {
              VStack(alignment: .leading, spacing: 8) {
                TextField("关键词或搜索条件", text: $filter).frame(width: 264)
                Text(#"例如 in:tag:"工具" 或 in:language:"Swift""#).font(.caption).foregroundStyle(.secondary)
                Button("完成") { filterEditor = false }.keyboardShortcut(.defaultAction)
              }.padding(15)
            }
        }
      }
      PreferenceRow("单击 / Return") {
        actionPicker("单击或 Return 的动作", selection: Binding(
          get: { QuickAction.primary(primary, legacyOpens: legacyOpens) }, set: { primary = $0.rawValue }
        ))
      }
      PreferenceRow("⌥ 单击 / Return") { actionPicker("Option 动作", selection: $option) }
      PreferenceRow("⌘ 单击 / Return") { actionPicker("Command 动作", selection: $command) }
      PreferenceRow("快速预览") {
        VStack(alignment: .leading, spacing: 5) {
          Picker("预览尺寸", selection: $previewSize) {
            ForEach(QuickPreviewSize.allCases) { Text($0.rawValue).tag($0) }
          }.labelsHidden().frame(width: 128)
          Toggle("打开助手时展开预览", isOn: $previewOnOpen)
        }
      }
      PreferenceRow("显示助手") { ShortcutRecorder(shortcuts: shortcuts, action: .quick) }
    }
  }

  private func actionPicker(_ title: String, selection: Binding<QuickAction>) -> some View {
    Picker(title, selection: selection) {
      ForEach(QuickAction.allCases) { Text($0.rawValue).tag($0) }
    }.labelsHidden().frame(width: 208)
  }
}
